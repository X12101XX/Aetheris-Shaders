// ==============================================================================
// Aetheris Shaders — Coexisting Volumetric Low Clouds and Layered Mid / High Clouds
// Hardware-accelerated noisetex + seam-free 3D Worley cauliflower sculpting,
// empty-space skipping, 3-octave Beer-Powder multi-scattering, cloud-to-cloud
// self-shadowing, terrain depth feathering & synchronized cloud shadows.
// Both VOLUMETRIC_CLOUDS and PLANAR_CLOUDS are independently toggleable!
// ==============================================================================
#ifndef AETHERIS_CLOUDS_GLSL
#define AETHERIS_CLOUDS_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/atmosphere/sky.glsl"

#ifndef AETHERIS_NOISETEX_UNIFORM
#define AETHERIS_NOISETEX_UNIFORM
uniform sampler2D noisetex;
#endif

const float CLOUD_EARTH_R = 31250.0;

const float CLOUD_PROXY_HEIGHT = 0.27;

float cloudDepth(float rainFactor) {
    return mix(120.0, 205.0, rainFactor);
}

// Exact cancellation-free curved-shell altitude above sea level (matches spherical intersection)
float getCloudCurvedAlt(vec3 pos, vec3 camPos) {
    vec2 dXZ = pos.xz - camPos.xz;
    float h = length(dXZ);
    float r = CLOUD_EARTH_R + pos.y;
    return pos.y + (h * h) / (length(vec2(h, r)) + r);
}

// Fast 2D macro weather + cumulus cluster silhouette with altitude wind shear (4 textureLod taps)
float sampleCloudBase(vec3 pos, float heightFrac, float time, float coverage, float rainFactor, out float cloudType) {
    const float noiseRes = float(noiseTextureResolution);
    vec2 wind  = vec2(time * 2.8, time * 1.35);
    vec2 shear = vec2(28.0, 13.5) * heightFrac * mix(0.65, 1.15, rainFactor);
    vec2 worldXZ = pos.xz + wind + shear;

    // Low-frequency weather fronts create realistic clearings & towering cloud banks
    float weather = smoothTexNoise2D(noisetex, worldXZ * 0.00072 + vec2(3.7, 8.1), noiseRes);
    float macro   = texFbm2D(noisetex, worldXZ * 0.0042, 2, noiseRes);
    float cellRaw = smoothTexNoise2D(noisetex, worldXZ * vec2(0.009, 0.015) + vec2(5.2, 1.3), noiseRes);
    // Gentle parabolic rounding centered at ~0.5 for crisp distinct puff clusters
    float cellBillow = cellRaw * 0.72 + (1.0 - sq(cellRaw * 2.0 - 1.0)) * 0.28 - 0.045;

    // St / Sc occupy stable fronts, Cu / Cb grow in convective regions.
    cloudType = smoothstep(0.22, 0.71, weather);
    float storm = rainFactor * smoothstep(0.45, 0.79, weather);
    float h = heightFrac;
    float localTop = mix(0.37, 0.78, cloudType) + 0.22 * storm;
    float anvil = storm * smoothstep(0.65, 0.82, h);
    float crown = smoothstep(0.27, localTop, h);
    float threshold = mix(0.71, 0.32, coverage) + 0.067 * (1.0 - rainFactor) + 0.095 * crown - 0.19 * anvil;
    float baseNoise = macro * 0.56 + cellBillow * 0.31 + weather * 0.13;
    float towers = smoothstep(threshold, threshold + 0.20, baseNoise);
    towers *= 1.0 - smoothstep(localTop * mix(0.53, 0.90, anvil), localTop, h);

    // Low flat mist banks and rolling rows with gaps between the rolls.
    float stratus = (1.0 - smoothstep(0.025, 0.17, weather)) * (0.42 + 0.24 * macro);
    float rolls = smoothstep(0.57, 0.87, cellRaw + 0.32 * (macro - 0.5));
    float sc = rolls * (1.0 - cloudType) * smoothstep(0.12, 0.32, weather);
    float low = mix(0.43, 1.0, rainFactor) * max(stratus, sc) * (1.0 - smoothstep(0.15, 0.30 + 0.14 * rolls, h));

    // Mammatus hang below the storm base. Only sample pockets near that base.
    float floorH = 0.025 + 0.17 * storm;
    if (storm > 0.0 && h < 0.30) {
        float pockets = smoothTexNoise2D(noisetex, (pos.xz + wind) * 0.023, noiseRes);
        floorH -= 0.18 * storm * smoothstep(0.18, 0.85, pockets);
    }
    return max(towers, low) * smoothstep(floorH, floorH + 0.10, h);
}

// Apply 3D volumetric cauliflower Worley + wispy noisetex erosion to an already-sampled 2D base density
float erodeCloudDensity(float base, vec3 pos, float heightFrac, float time, int detailLevel) {
    if (base <= 0.001) return 0.0;
    if (detailLevel <= 0) return base;

    const float noiseRes = float(noiseTextureResolution);
    // Upward thermal convection drift makes cumulus turrets gently billow over time
    vec3 dp = (pos + vec3(time * 3.6, -time * 0.45, time * 1.75)) * 0.027;

    float detail;
    if (detailLevel == 1) {
        float n3 = smoothTexNoise3D(noisetex, dp, noiseRes);
        detail = mix(n3, 1.0 - sq(n3 * 2.0 - 1.0), 0.42);
    } else {
        vec3 puffPos = dp;
        puffPos.xz = mat2(0.8, 0.6, -0.6, 0.8) * dp.xz;
        float wPuff = worley3DFast(puffPos * 1.15);
        float wisp  = smoothTexNoise3D(noisetex, dp * 2.45 + vec3(4.3, -time * 0.08, 7.1), noiseRes);
        if (detailLevel >= 3) {
            float fineWisp = smoothTexNoise3D(noisetex, dp * 4.90 - vec3(time * 0.14, 1.9, time * 0.09), noiseRes);
            wisp = wisp * 0.68 + fineWisp * 0.32;
        }
        // Plump Worley cauliflower domes in mid-body, wispy wind-sheared tufts along upper crowns
        detail = mix(wPuff, wisp, mix(0.46, 0.62, smoothstep(0.35, 0.92, heightFrac)));
    }

    float erodeStrength = mix(0.46, 0.73, smoothstep(0.06, 0.84, heightFrac));
    float erode = (1.0 - detail) * erodeStrength * (1.0 - base * 0.26);
    float d = remap(base, erode, 1.0, 0.0, 1.0);

    // Denser sculpted crowns with softly grounded condensation bases
    return d * mix(0.77, 1.15, detail) * mix(0.74, 1.18, smoothstep(0.0, 0.42, heightFrac));
}

// Sculpted 3D towering cumulus density field (2D early-out -> 3D Worley cauliflower + wispy turbulence)
// detailLevel: 0 = fast 2D base only, 1 = 3D noisetex billow, 2 = 3D Worley + wisp, 3 = Ultra dual-octave wisp
float sampleCloudDensity(vec3 pos, float heightFrac, float time, float coverage, float rainFactor, int detailLevel) {
    float cloudType = 0.0;
    float base = sampleCloudBase(pos, heightFrac, time, coverage, rainFactor, cloudType);
    return erodeCloudDensity(base, pos, heightFrac, time, detailLevel);
}

// Ultra-fast cloud shadow projection for Volumetric Fog & Godrays (synchronized with 3D cloud deck)
float getFastCloudShadow(vec3 worldPos, vec3 lightDir, float time, float rainStrength) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return 1.0;
#else
#ifndef VOLUMETRIC_CLOUDS
    return 1.0;
#else
    if (lightDir.y < 0.06) return 1.0;
    float t = (CLOUD_ALTITUDE + CLOUD_PROXY_HEIGHT * cloudDepth(rainStrength) - worldPos.y) / max(lightDir.y, 0.16);
    if (t < 0.0 || t > 2200.0) return 1.0;
    vec3 p = worldPos + lightDir * t;
    float cov = mix(CLOUD_COVERAGE, 0.86, rainStrength);
    float ct = 0.0;
    float d = sampleCloudBase(p, CLOUD_PROXY_HEIGHT, time, cov, rainStrength, ct);
    return mix(1.0, 0.32, saturate(d * 1.45));
#endif
#endif
}

// Mid and high decks share a wind field with their projected shadows.
vec2 cloudPlaneUV(vec2 xz, float time, float speed) {
    return (xz + vec2(1.0, 0.38) * (time * speed)) * 0.001;
}

float cloudFront(vec2 uv) {
    return smoothTexNoise2D(noisetex, uv + vec2(16.2, 7.3), float(noiseTextureResolution));
}

// Fast cloud shadow projection onto terrain & water (works with either or both layers!)
float getCloudShadow(vec3 worldPos, vec3 lightDir, float time, float rainStrength) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return 1.0;
#else
    if (lightDir.y < 0.06) return 1.0;
    float shadow = 1.0;
#ifdef VOLUMETRIC_CLOUDS
    {
        float t = (CLOUD_ALTITUDE + CLOUD_PROXY_HEIGHT * cloudDepth(rainStrength) - worldPos.y) / max(lightDir.y, 0.16);
        if (t >= 0.0 && t <= 2200.0) {
            vec3 p = worldPos + lightDir * t;
            float cov = mix(CLOUD_COVERAGE, 0.86, rainStrength);
            float ct = 0.0;
            float d = sampleCloudBase(p, CLOUD_PROXY_HEIGHT, time, cov, rainStrength, ct);
            shadow = min(shadow, mix(1.0, 0.38, saturate(d * 1.45)));
        }
    }
#endif
#ifdef PLANAR_CLOUDS
    {
        float tP = (CLOUD_ALTITUDE + 240.0 - worldPos.y) / max(lightDir.y, 0.20);
        if (tP >= 0.0 && tP <= 3200.0) {
            vec2 pp = cloudPlaneUV(worldPos.xz + lightDir.xz * tP, time, 5.2);
            shadow *= 1.0 - 0.10 * smoothstep(0.66, 0.92, cloudFront(pp)) - 0.12 * rainStrength;
        }
    }
#endif
    return shadow;
#endif
}

// ------------------------------------------------------------------------------
// Jittered elliptical cells. The compact kernel vanishes before any of
// the four candidate centres can exit the neighbourhood.
float cloudCells(vec2 uv, float radius) {
    vec2 base = floor(uv);
    vec2 f = fract(uv);
    float d2 = 1.0;
    for (int i = 0; i < 4; ++i) {
        vec2 offset = vec2(i % 2, i / 2);
        vec2 d = f - offset - (hash22(base + offset) - 0.5) * 0.54;
        d2 = min(d2, dot(d,d));
    }
    return 1.0 - smoothstep(0.02, radius * radius, d2);
}

// A single isolated formation per selected weather cell. Keep its entire
// silhouette inside the cell so panning across a boundary cannot cut it off.
vec4 specialCloud(vec2 p, AtmosphereParams a, vec3 lit, float warp) {
    vec2 cell = floor(p + 0.5);
    vec2 seed = hash22(cell + vec2(33.7, 15.2));
    vec2 q = p - cell - (seed - 0.5) * 0.24;
    float tilt = (seed.y - 0.5) * 0.55;
    q.y += tilt * q.x;
    q *= mix(1.0, 1.32, seed.y);
    float choice = hash12(cell + vec2(62.4, 8.3));
    if (choice > 0.61 || abs(q.x) > 0.37 || abs(q.y) > 0.25) return vec4(0.0);

    float glow = 0.32 * a.dayFactor + a.sunsetFactor + 0.16 * a.nightFactor;
    if (choice < 0.32) {
        // Staggered lens caps, each with a cool belly and a sunlit lip.
        vec4 stack = vec4(0.0);
        for (int i = 0; i < 3; i++) {
            float level = float(i);
            vec2 uv = (q - vec2(0.017, 0.056) * (level - 1.0))
                    / vec2(0.30 - 0.057 * level, 0.061 - level * 0.008);
            uv.y += 0.22 * uv.x * uv.x + warp * 0.16;
            float r = dot(uv,uv);
            float mask = 1.0 - smoothstep(0.63, 1.08, r);
            vec3 color = lit * (0.67 + 0.30 * smoothstep(-0.5,0.65,uv.y));
            color += mix(vec3(0.32,0.46,1.0),vec3(1.0,0.54,0.27),level * 0.5)
                   * glow * smoothstep(0.32,0.89,r);
            stack.rgb = mix(stack.rgb, color, mask);
            stack.a = max(stack.a, mask);
        }
        return vec4(stack.rgb, stack.a * 0.88);
    }

    // Fallstreak hole with a broken ice rim and wind-drawn virga in the opening.
    vec2 uv = q / vec2(0.265,0.155);
    float r = length(uv) + 0.15 * warp;
    float rim = smoothstep(0.59,0.83,r) * (1.0 - smoothstep(0.86,1.23,r));
    float tail = uv.x + 0.31 * uv.y + 0.18 * warp;
    float wisps = smoothTexNoise2D(noisetex, vec2(tail * 26.0,uv.y * 2.2), float(noiseTextureResolution));
    float virga = exp(-sq(tail * 3.6)) * (1.0 - smoothstep(0.29,0.84,r)) * wisps;
    vec3 opal = 0.5 + 0.5 * cos(vec3(0.0,2.1,4.2) + 8.0*r + uv.x*2.0);
    return vec4(lit * 0.74 + opal * glow * 1.35, rim * (0.53 + warp * 0.64) + virga * 0.64);
}

// Straight alpha here. Callers premultiply once when placing behind the volume.
vec4 evaluatePlanarClouds(vec3 dir, vec3 camPos, AtmosphereParams a, float time) {
#ifndef PLANAR_CLOUDS
    return vec4(0.0);
#else
    if (dir.y <= 0.022) return vec4(0.0);
    const float res = float(noiseTextureResolution);
    float fade = smoothstep(0.022, 0.18, dir.y);
    float mu = saturate(dot(dir, a.lightDir));
    float rain = a.rainFactor;
    vec3 light = a.directColor * (0.18 + 0.12 * pow5(mu));
    vec3 fill = mix(a.skyHorizon, a.skyZenith, 0.32);
    vec3 rose = a.skySunsetTint * vec3(0.88, 0.65, 0.92);
    vec4 sky = vec4(0.0);

    // Ice crystals: Ci brush strokes, Cc scales and a Cs veil with a 22 degree halo.
    float highDist = (CLOUD_ALTITUDE + 560.0 - camPos.y) / dir.y;
    if (highDist > 0.0) {
        vec2 p = cloudPlaneUV(camPos.xz + dir.xz * highDist, time, 9.0);
        float front = cloudFront(p * 0.64);
        float bend = texFbm2D(noisetex, p * 1.65, 2, res) - 0.5;
        vec2 q = vec2(p.x, p.y + 0.22 * p.x + 0.39 * bend);
        float strands = texFbm2D(noisetex, q * vec2(4.6, 32.0), 3, res);
        float ci = smoothstep(0.43, 0.81, strands + bend * 0.32) * smoothstep(0.48, 0.81, front);
        float breakup = smoothTexNoise2D(noisetex, q * 13.0, res);
        float cc = cloudCells(q * vec2(17.0, 23.0) + vec2(breakup, -breakup) * 0.36,
                              0.31 + 0.36 * breakup)
                 * smoothstep(0.72, 0.93, front - 0.25 * bend)
                 * smoothstep(0.44, 0.76, breakup);
        float cs = smoothstep(0.53, 0.92, front + rain * 0.32);
        float halo = exp(-sq((mu - 0.92718) * 115.0)) * cs;
        float alpha = 0.25 * ci + 0.27 * cc + 0.10 * cs + 0.18 * halo;
        vec3 col = light + fill * 0.65 + rose + a.directColor * halo * 0.24;

        // Rare pearlescent folds near twilight, then cold luminous noctilucent threads.
        float pearl = (a.sunsetFactor + 0.28 * a.dayFactor) * smoothstep(0.54, 0.84, front)
                    * smoothstep(0.24,0.68,strands + bend);
        vec3 iridescence = 0.5 + 0.5 * cos(vec3(0.0, 2.1, 4.2) + bend * 12.0 + strands * 3.0);
        float night = a.nightFactor * smoothstep(0.23, 0.50, dir.y) * smoothstep(0.49, 0.78, strands)
                    * (1.0 - smoothstep(0.20, 0.48, front));
        col += iridescence * pearl * 0.84 + vec3(0.12, 0.43, 0.82) * night;
        alpha += 0.54 * pearl + 0.74 * night;
        sky = vec4(col, saturate(alpha) * fade * exp(-highDist * 0.00008)
                      * (1.0 - 0.76 * rain) * smoothstep(0.0, 35.0, highDist));
    }

    // Ac banks, a milky As sheet, and a dark continuous Ns curtain in rain.
    float midDist = (CLOUD_ALTITUDE + 240.0 - camPos.y) / dir.y;
    if (midDist <= 0.0) return sky;
    vec2 p = cloudPlaneUV(camPos.xz + dir.xz * midDist, time, 5.2);
    float front = cloudFront(p);
    float warp = texFbm2D(noisetex, p * 3.6, 2, res) - 0.5;
    vec2 q = vec2(p.x + warp * 0.075, p.y - p.x * 0.28 + warp * 0.13);
    float ac = cloudCells(q * vec2(7.2, 12.0), 0.57 + 0.24 * warp)
             * smoothstep(0.68, 0.91, front + warp * 0.38)
             * smoothstep(-0.06, 0.19, warp);
    float sheet = smoothstep(0.80, 1.03, front + warp * 0.21);
    float ns = rain * (0.83 + 0.16 * warp);
    vec3 col = fill * (0.73 - 0.21 * sheet) + light * (1.08 - 0.42 * ac) + rose;
    col = mix(col, fill * (0.45 + 0.23 * warp), rain);
    vec4 rare = specialCloud(p * 0.87 + vec2(0.15,-0.46), a, fill * 0.61 + light + rose, warp);
    rare.a *= (1.0 - rain) * smoothstep(0.12, 0.36, dir.y);
    float ordinary = saturate(ac * 0.46 + sheet * 0.28 + ns) * (1.0 - rare.a);
    float alpha = ordinary + rare.a;
    col = (col * ordinary + rare.rgb * rare.a) / max(alpha,1e-5);
    alpha *= fade * exp(-midDist * 0.00011) * smoothstep(0.0, 35.0, midDist);
    float behind = sky.a * (1.0 - alpha);
    return vec4((col * alpha + sky.rgb * behind) / max(alpha + behind, 1e-5), alpha + behind);
#endif
}

// Fast analytic bounding check to skip cloud-terrain compositing on 99% of ground pixels
bool rayMightHitClouds(vec3 worldDir, vec3 camPos, float maxDist, float rainFactor) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return false;
#else
#ifndef VOLUMETRIC_CLOUDS
    return false;
#else
    float cloudBase = CLOUD_ALTITUDE;
    float cloudTop  = cloudBase + cloudDepth(rainFactor);
    if (camPos.y >= cloudBase - 2.0) {
        return camPos.y <= cloudTop + 2.0 || worldDir.y < -0.005;
    }
    // Below cloud deck: only intersects before terrain if endpoint + earth curvature reaches cloudBase
    float endY = camPos.y + worldDir.y * maxDist;
    float maxCurvLift = (maxDist * maxDist) / (2.0 * CLOUD_EARTH_R);
    return (endY + maxCurvLift) > (cloudBase - 2.0);
#endif
#endif
}

// ------------------------------------------------------------------------------
// Core 3D Volumetric Cumulus + High-Altitude Planar Cloud Integrator
// Supports both sky rendering (includePlanar=true) and terrain-occluded 3D cloud
// compositing (includePlanar=false, soft mountain depth feathering + aerial haze)
// ------------------------------------------------------------------------------
vec4 renderVolumetricCloudsCore(
    vec3 worldDir,
    vec3 camPos,
    AtmosphereParams a,
    float time,
    float dither,
    float maxDist,
    vec4 lightningBoltPos,
    bool includePlanar,
    bool terrainOccluded,
    vec3 aerialSkyCol
) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return vec4(0.0);
#else
    vec3 dir = safeNormalize(worldDir);

#ifndef VOLUMETRIC_CLOUDS
    if (!includePlanar) return vec4(0.0);
    vec4 planarOnly = evaluatePlanarClouds(dir, camPos, a, time);
    return vec4(planarOnly.rgb * planarOnly.a, planarOnly.a);
#else
    float cloudBase = CLOUD_ALTITUDE;
    // Tall sculpted 3D cumulus deck (120 blocks clear -> 205 blocks stormy thunderheads!)
    float cloudThickness = cloudDepth(a.rainFactor);
    float cloudTop = cloudBase + cloudThickness;

    // Fast early-out when well below cloud base and looking below horizon
    if (dir.y < -0.06 && camPos.y < cloudBase - 24.0) {
        if (!includePlanar) return vec4(0.0);
        vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
        return vec4(planar.rgb * planar.a, planar.a);
    }

    // Exact cancellation-free spherical-shell ray intersection
    float rEye  = CLOUD_EARTH_R + camPos.y;
    float b     = rEye * dir.y;
    float cBase = (camPos.y - cloudBase) * (2.0 * CLOUD_EARTH_R + camPos.y + cloudBase);
    float cTop  = (camPos.y - cloudTop)  * (2.0 * CLOUD_EARTH_R + camPos.y + cloudTop);
    float discBase = b * b - cBase;
    float discTop  = b * b - cTop;

    float tStart = 0.0;
    float tEnd   = 0.0;
    if (camPos.y < cloudBase) {
        if (discBase < 0.0 || discTop < 0.0) {
            if (!includePlanar) return vec4(0.0);
            vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
            return vec4(planar.rgb * planar.a, planar.a);
        }
        tStart = max(-b + sqrt(discBase), 0.0);
        tEnd   = max(-b + sqrt(discTop),  0.0);
    } else if (camPos.y <= cloudTop) {
        tStart = 3.0;
        if (dir.y < 0.0 && discBase >= 0.0) {
            float tHitBase = -b - sqrt(discBase);
            tEnd = tHitBase > tStart ? tHitBase : max(-b + sqrt(max(discTop, 0.0)), tStart);
        } else {
            tEnd = max(-b + sqrt(max(discTop, 0.0)), tStart);
        }
    } else {
        if (dir.y >= 0.0 || discTop < 0.0) {
            if (!includePlanar) return vec4(0.0);
            vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
            return vec4(planar.rgb * planar.a, planar.a);
        }
        float sqrtTop = sqrt(discTop);
        tStart = max(-b - sqrtTop, 0.0);
        if (discBase >= 0.0) {
            tEnd = max(-b - sqrt(discBase), tStart);
        } else {
            tEnd = max(-b + sqrtTop, tStart);
        }
    }

    tEnd = min(tEnd, min(maxDist, 3800.0));
    if (tEnd <= tStart + 1.0) {
        if (!includePlanar) return vec4(0.0);
        vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
        return vec4(planar.rgb * planar.a, planar.a);
    }

#if CLOUD_QUALITY == 1
    const int MAX_STEPS   = 24;
    const int LIGHT_STEPS = 3;
    const int DETAIL      = 1;
#elif CLOUD_QUALITY == 2
    const int MAX_STEPS   = 36;
    const int LIGHT_STEPS = 5;
    const int DETAIL      = 2;
#else
    const int MAX_STEPS   = 52;
    const int LIGHT_STEPS = 6;
    const int DETAIL      = 3;
#endif

    float raySpan   = tEnd - tStart;
    // Clamp minimum step size so thin cloud slivers clipping against mountain peaks exit in a few steps
    float baseStep  = max(raySpan / (float(MAX_STEPS) * 1.12), 2.5);
    float coverage  = mix(CLOUD_COVERAGE, 0.86, a.rainFactor);

    // Precompute 3-octave multi-scattering phase functions outside raymarch loop
    float cosTheta = dot(dir, a.lightDir);
    float silverLining = safePow(saturate(cosTheta), 14.0) * 0.58 * (1.0 - a.rainFactor * 0.68);
    float phase0 = dualPhaseHG(cosTheta, 0.76, -0.26, 0.24) * 3.8 + silverLining;
    float phase1 = phaseHG(cosTheta, 0.34) * 3.6;
    float phase2 = phaseHG(cosTheta, 0.06) * 3.2;
    float forwardBias = smoothstep(-0.15, 0.65, cosTheta);

    vec3 sunCol = a.directColor * mix(0.96, 0.44, a.rainFactor);
    vec3 ambTop = mix(a.skyZenith, a.skyHorizon, 0.60) * mix(0.54, 0.78, a.rainFactor)
                + vec3(luminance(a.skyHorizon)) * mix(0.16, 0.08, a.rainFactor);
    vec3 ambBot = mix(a.ambientSky * 0.54, a.skyHorizon * 0.36, 0.44) + a.ambientGround * 0.32;

    // Normalized sun/moon light direction (clamped min pitch avoids infinite light paths at horizon)
    vec3 lDir = a.lightDir;
    lDir.y = max(lDir.y, 0.15);
    lDir = safeNormalize(lDir);

    float maxLightReach = cloudThickness * 1.45;
    const float INV_LIGHT_STEPS = 1.0 / float(LIGHT_STEPS);
    // Independent golden-ratio dither for light-march breaks diagonal correlation
    float lJitter = fract(dither + 0.61803398875);
    float extinctScale = mix(0.036, 0.048, a.rainFactor);
    float featherSpan = clamp(baseStep * 1.5, 8.0, 24.0);
    float invRaySpan  = 1.0 / max(raySpan, 1.0);

    vec3 accumLight    = vec3(0.0);
    float transmittance = 1.0;
    float weightedDist  = 0.0;
    float distWeightSum = 0.0;

    // Adaptive empty-space skipping: march at 1.8x stride through clear sky, backtrack on cloud hit
    float t = tStart + dither * min(baseStep * 0.82, raySpan);
    bool inCloud = false;
    int emptyCount = 0;

    for (int i = 0; i < MAX_STEPS; i++) {
        if (transmittance < 0.012 || t >= tEnd) break;

        // Progressive radial expansion: ~27% finer near entry, smoothly wider toward far end, spans full raySpan
        float progress    = saturate((t - tStart) * invRaySpan);
        float distExpand  = mix(0.82, 1.48, progress);
        float nominalStep = baseStep * distExpand;
        float marchStep   = inCloud ? min(nominalStep, tEnd - t) : min(nominalStep * 1.80, tEnd - t);

        vec3 pos = camPos + dir * t;
        float curvedAlt = getCloudCurvedAlt(pos, camPos);
        float hFrac = saturate((curvedAlt - cloudBase) / cloudThickness);

        float ct = 0.0;
        float baseD = sampleCloudBase(pos, hFrac, time, coverage, a.rainFactor, ct);

        if (baseD <= 0.001) {
            if (inCloud) {
                emptyCount++;
                if (emptyCount >= 2) {
                    inCloud = false;
                }
            }
            t += marchStep;
            continue;
        }

        // First cloud entry while fast-skipping: backtrack half a stride to preserve crisp entry silhouette
        if (!inCloud) {
            inCloud = true;
            emptyCount = 0;
            float backT = max(t - nominalStep * 0.85, tStart);
            if (backT < t - 0.5) {
                t = backT;
                pos = camPos + dir * t;
                curvedAlt = getCloudCurvedAlt(pos, camPos);
                hFrac = saturate((curvedAlt - cloudBase) / cloudThickness);
                baseD = sampleCloudBase(pos, hFrac, time, coverage, a.rainFactor, ct);
            }
        } else {
            emptyCount = 0;
        }

        float integStep = min(nominalStep, tEnd - t);
        float density = erodeCloudDensity(baseD, pos, hFrac, time, DETAIL);
        if (density > 0.002) {
            // Soft terrain intersection feathering so clouds wrap smoothly around mountain peaks
            if (terrainOccluded) {
                density *= smoothstep(0.0, featherSpan, maxDist - t);
            }

            if (density > 0.001) {
                // Exponentially expanding directional light-march (local crevices -> cloud-to-cloud shadows)
                float lightTau = 0.0;
                for (int j = 0; j < LIGHT_STEPS; j++) {
                    float lf0 = float(j) * INV_LIGHT_STEPS;
                    float lf1 = float(j + 1) * INV_LIGHT_STEPS;
                    float ld0 = maxLightReach * (lf0 * lf0);
                    float ld1 = maxLightReach * (lf1 * lf1);
                    float ldt = ld1 - ld0;
                    float lDist = mix(ld0, ld1, 0.35 + 0.45 * lJitter);
                    vec3 lPos = pos + lDir * lDist;
                    float lAlt = getCloudCurvedAlt(lPos, camPos);
                    if (lAlt >= cloudTop) break;
                    if (lAlt <= cloudBase) continue;
                    float lh = (lAlt - cloudBase) / cloudThickness;
                    int lDetail = (j == 0 && DETAIL >= 2) ? 1 : 0;
                    lightTau += sampleCloudDensity(lPos, lh, time, coverage, a.rainFactor, lDetail) * ldt * 0.034;
                    if (lightTau > 6.5) break;
                }

                // True step-independent Beer-Powder + 3-Octave Multi-Scattering energy sum
                float powder    = 1.0 - 0.68 * exp(-lightTau * 2.15);
                float effPowder = mix(powder, 1.0, forwardBias * 0.78);
                float ms0 = exp(-lightTau) * effPowder;
                float ms1 = exp(-lightTau * 0.30) * 0.62;
                float ms2 = exp(-lightTau * 0.09) * 0.36;

                vec3 directScatter = sunCol * (ms0 * phase0 + ms1 * phase1 + ms2 * phase2);

                // Warm golden-rose sunset under-lighting across sculpted cloud bellies & rims
                vec3 sunsetBelly = mix(a.skySunsetTint * vec3(1.18, 0.70, 0.48), a.skySunsetTint * 1.24, hFrac);
                float sunLitHint = mix(ms1, ms0, 0.45);
                directScatter += sunsetBelly * (0.22 + 0.78 * sunLitHint) * (0.56 + 0.44 * (1.0 - hFrac)) * 0.92;

                // Vertical ambient occlusion & density self-shadowing give undersides authentic 3D mass
                vec3 ambientScatter = mix(ambBot, ambTop, smoothstep(0.0, 0.84, hFrac));
                float ambAO = mix(0.54, 1.08, smoothstep(0.0, 0.76, hFrac))
                            * mix(0.68, 1.0, exp(-density * 0.90));
                ambientScatter *= ambAO;

#ifdef LIGHTNING_EFFECTS
                // Electrifying internal thunderhead illumination when a lightning bolt strikes
                if (lightningBoltPos.w > 0.5) {
                    vec3 toBolt = (camPos + lightningBoltPos.xyz) - pos;
                    float boltD2 = dot(toBolt.xz, toBolt.xz) + 0.25 * toBolt.y * toBolt.y + 1600.0;
                    float boltFlash = 14500.0 / boltD2;
                    ambientScatter += vec3(0.55, 0.76, 1.38) * min(boltFlash, 4.6) * (1.15 - 0.50 * hFrac);
                }
#endif

                vec3 stepRadiance = directScatter + ambientScatter;
                float sigma = density * integStep * extinctScale;
                float stepTrans = exp(-sigma);
                float stepAlpha = 1.0 - stepTrans;
                float contribW  = transmittance * stepAlpha;

                accumLight    += contribW * stepRadiance;
                weightedDist  += t * contribW;
                distWeightSum += contribW;
                transmittance *= stepTrans;
            }
        }
        t += integStep;
    }

    float rawAlpha = 1.0 - transmittance;
    float avgDist  = distWeightSum > 1e-5 ? (weightedDist / distWeightSum) : tStart;

    // Keep nearby clouds fully solid when flying inside/above cloud deck while fading distant horizon seamlessly
    float inDeckLift = saturate((camPos.y - cloudBase + 16.0) * 0.0045);
    float horizFade  = smoothstep(0.004, 0.095, abs(dir.y) + inDeckLift);
    float distTrans  = exp(-max(avgDist, 0.0) * mix(0.00034, 0.00056, a.rainFactor));

    if (terrainOccluded) {
        // Over terrain: preserve true cloud occlusion while shifting distant clouds into directional sky haze
        vec3 cloudHazed = mix(aerialSkyCol * rawAlpha, accumLight, distTrans * horizFade);
        return vec4(max(cloudHazed, vec3(0.0)), saturate(rawAlpha));
    }

    float cloudAlpha;
    if (maxOf(aerialSkyCol) > 1e-5) {
        // Physical sky-pass aerial perspective: distant clouds properly occlude sun/moon/stars behind them
        // while their lit radiance dissolves seamlessly into atmospheric scattering (aerialSkyCol)!
        cloudAlpha = rawAlpha * horizFade;
        accumLight = mix(aerialSkyCol * cloudAlpha, accumLight * horizFade, distTrans);
    } else {
        float aerialTrans = distTrans * horizFade;
        cloudAlpha = rawAlpha * aerialTrans;
        accumLight *= aerialTrans;
    }

    // Defer high-altitude planar cloud evaluation until after 3D march (skip when opaque cumulus already blocks sky!)
    if (includePlanar && cloudAlpha < 0.985) {
        vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
        accumLight += planar.rgb * planar.a * (1.0 - cloudAlpha);
        cloudAlpha  = saturate(cloudAlpha + planar.a * (1.0 - cloudAlpha));
    }

    return vec4(max(accumLight, vec3(0.0)), cloudAlpha);
#endif
#endif
}

// Primary sky-pass entry point with atmospheric haze color (occludes stars/sun cleanly behind distant clouds)
vec4 renderVolumetricClouds(
    vec3 worldDir,
    vec3 camPos,
    AtmosphereParams a,
    float time,
    float dither,
    float maxDist,
    vec4 lightningBoltPos,
    vec3 aerialSkyCol
) {
    return renderVolumetricCloudsCore(worldDir, camPos, a, time, dither, maxDist, lightningBoltPos, true, false, aerialSkyCol);
}

// Backward-compatible 7-argument overload
vec4 renderVolumetricClouds(
    vec3 worldDir,
    vec3 camPos,
    AtmosphereParams a,
    float time,
    float dither,
    float maxDist,
    vec4 lightningBoltPos
) {
    return renderVolumetricCloudsCore(worldDir, camPos, a, time, dither, maxDist, lightningBoltPos, true, false, vec3(0.0));
}

// Backward-compatible 6-argument overload
vec4 renderVolumetricClouds(vec3 worldDir, vec3 camPos, AtmosphereParams a, float time, float dither, float maxDist) {
    return renderVolumetricCloudsCore(worldDir, camPos, a, time, dither, maxDist, vec4(0.0), true, false, vec3(0.0));
}

// Terrain-occluded 3D cloud overlay (for flying in/above clouds & mountain peaks piercing clouds)
vec4 renderVolumetricCloudsOverTerrain(
    vec3 worldDir,
    vec3 camPos,
    AtmosphereParams a,
    float time,
    float dither,
    float maxDist,
    vec4 lightningBoltPos,
    vec3 aerialSkyCol
) {
    return renderVolumetricCloudsCore(worldDir, camPos, a, time, dither, maxDist, lightningBoltPos, false, true, aerialSkyCol);
}

// ------------------------------------------------------------------------------
// Fast Analytic Single-Plane Cloud Reflection (for Water & Glossy Reflections)
// Synchronized with sampleCloudBase + noisetex; respects VOLUMETRIC_CLOUDS & PLANAR_CLOUDS!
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
        float planeAlt = CLOUD_ALTITUDE + CLOUD_PROXY_HEIGHT * cloudDepth(a.rainFactor);
        float deltaY = planeAlt - camPos.y;
        if (deltaY > 1.0) {
            float dist = deltaY / (dir.y + 0.052);
            if (dist <= 3800.0) {
                vec3 hitPos = camPos + dir * dist;
                float coverage = mix(CLOUD_COVERAGE, 0.86, a.rainFactor);

                float ct = 0.0;
                float d = sampleCloudBase(hitPos, CLOUD_PROXY_HEIGHT, time, coverage, a.rainFactor, ct);

                if (d > 0.002) {
                    vec3 lDir = a.lightDir;
                    lDir.y = max(lDir.y, 0.20);
                    lDir = safeNormalize(lDir);
                    vec3 sunHitPos = hitPos + lDir * 44.0;
                    float ctS = 0.0;
                    float dSun = sampleCloudBase(sunHitPos, 0.56, time, coverage, a.rainFactor, ctS);
                    float litFactor = mix(exp(-dSun * 1.90), exp(-dSun * 0.45) * 0.65, 0.38);

                    float cosTheta = dot(dir, a.lightDir);
                    float phase  = dualPhaseHG(cosTheta, 0.70, -0.22, 0.26);
                    float silver = safePow(saturate(cosTheta), 10.0) * 0.42 * (1.0 - a.rainFactor * 0.65);

                    vec3 sunCol = a.directColor * mix(0.92, 0.44, a.rainFactor);
                    vec3 ambCol = mix(a.ambientSky * 0.68, a.skyHorizon * 0.78, 0.48) + a.ambientGround * 0.20;
                    vec3 cloudCol = sunCol * litFactor * (phase * 3.4 + silver * 1.15)
                                  + a.skySunsetTint * mix(0.32, 1.0, litFactor) * 0.82
                                  + ambCol;

                    float distFade = exp(-dist * 0.00042) * smoothstep(0.015, 0.14, dir.y);
                    float alpha = saturate(d * 0.92) * distFade;
                    finalCol = cloudCol * alpha;
                    finalAlpha = alpha;
                }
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
