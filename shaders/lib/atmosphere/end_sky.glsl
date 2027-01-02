// ==============================================================================
// Aetheris Shaders — End Deep-Space Real Galaxy Dome & Orbiting Gargantua
// Features:
//   - Real-universe deep-space galaxies on exact per-object tangent planes
//     (zero polar pinching, zero horizon seams, feathery Hubble/JWST falloffs):
//       M31 Andromeda (+ M32 & M110), M51 Whirlpool (+ NGC 5195 tidal bridge),
//       M104 Sombrero, M101 Pinwheel, M33 Triangulum & Cartwheel Ring Galaxy
//   - Equal-angle 6-face cubemap spectral starfield (O/B/A/F/G/K/M blackbody
//     temperatures) with analytical pixel-footprint anti-aliasing (TAA-safe)
//   - Restrained Lone Trail low-purple Xuan-cyan / slate-steel galactic dust band
//   - Dynamically orbiting Gargantua black hole with Interstellar-grade thin
//     Keplerian equatorial disk, sleek upper/lower lensed Einstein arches,
//     relativistic Doppler beaming, razor-sharp photon ring & live gravitational
//     lensing of background stars and real galaxies
// ==============================================================================
#ifndef AETHERIS_END_SKY_GLSL
#define AETHERIS_END_SKY_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

// ------------------------------------------------------------------------------
// Gargantua Celestial Orbit & Basis (Full 360-deg Time Anchor in The End)
// All orbit periods are exact integer divisors of 3600.0s so Iris's hourly
// frameTimeCounter wrap produces zero discontinuity or TAA pop.
// ------------------------------------------------------------------------------
float getEndBlackHoleOrbitPhase(float time) {
#if END_BLACKHOLE_ORBIT == 0
    return 0.0;
#elif END_BLACKHOLE_ORBIT == 1
    // Celestial Slow: 30 min per full 360-deg orbit (2 exact cycles per 3600s)
    return mod(time, 3600.0) * (TAU / 1800.0);
#elif END_BLACKHOLE_ORBIT == 3
    // Fast Showcase: 3 min per full 360-deg orbit (20 exact cycles per 3600s)
    return mod(time, 3600.0) * (TAU / 180.0);
#else
    // Standard Orbit (default): 12 min per full 360-deg orbit (5 exact cycles per 3600s)
    return mod(time, 3600.0) * (TAU / 720.0);
#endif
}

// Elevated tilted celestial orbit:
//   - Phase 0 (also Static Locked mode) sits at (-0.728, +0.387, -0.566), ~22.7 deg
//     elevation looming behind the Obsidian Pillars from the End spawn platform.
//   - Smoothly sweeps 360 deg around the End sky between +22.7 deg and +53.9 deg
//     elevation so Gargantua remains a continuous visible time anchor that crosses
//     M104 Sombrero, M101 Pinwheel, M51 Whirlpool & M31 Andromeda for live lensing.
vec3 getEndBlackHoleDir(float time) {
    const vec3  ORBIT_AXIS = vec3(-0.200216,  0.963039, -0.180194);
    const vec3  ORBIT_U    = vec3(-0.770161, -0.268386, -0.578638);
    const vec3  ORBIT_V    = vec3(-0.605612,  0.022926,  0.795430);
    const float ORBIT_COS  = 0.62;
    const float ORBIT_SIN  = 0.7846018;

    float phase = getEndBlackHoleOrbitPhase(time);
    vec3 dir = ORBIT_AXIS * ORBIT_COS
             + (ORBIT_U * cos(phase) + ORBIT_V * sin(phase)) * ORBIT_SIN;
    return safeNormalize(dir);
}

// Backward-compatible 0-arg helper (returns phase-0 hero framing)
vec3 getEndBlackHoleDir() {
    return getEndBlackHoleDir(0.0);
}

// ------------------------------------------------------------------------------
// Real-Universe Deep-Space Galaxies (Exact Local Tangent-Plane Projection)
// Uses Chebyshev / double-angle identities (cos(2t)=x^2-y^2, sin(2t)=2xy) to
// guarantee zero atan() branch-cut seams and zero NaN at galaxy cores.
// ------------------------------------------------------------------------------
bool projectGalaxyPlane(
    vec3 dir,
    vec3 center,
    float cosBound,
    float angRadius,
    float cosRoll,
    float sinRoll,
    out vec2 p
) {
    float gDot = dot(dir, center);
    if (gDot <= cosBound) {
        p = vec2(0.0);
        return false;
    }
    vec3 gRight = safeNormalize(cross(vec3(0.0, 1.0, 0.0), center));
    vec3 gUp    = cross(center, gRight);
    vec2 raw    = vec2(dot(dir, gRight), dot(dir, gUp)) / (max(gDot, 0.15) * angRadius);
    p = vec2(raw.x * cosRoll - raw.y * sinRoll, raw.x * sinRoll + raw.y * cosRoll);
    return true;
}

// Multi-octave feathery filament noise for galaxy arms & molecular dust lanes
float galaxyFbm(vec2 p) {
#if END_SKY_QUALITY >= 3
    return fbm2D(p, 5);
#elif END_SKY_QUALITY == 2
    return fbm2D(p, 4);
#else
    return fbm2D(p, 3);
#endif
}

// Pinpoint embedded OB star-cluster sparkle inside spiral arms (avoids blotchy noise patches!)
float galaxyStarClusters(vec2 dp, float gridScale, float seed) {
    vec2 sc = dp * gridScale;
    vec2 id = floor(sc);
    vec2 f  = fract(sc);
    float h = hash12(id + seed);
    if (h < 0.72) return 0.0;
    vec2 pos = vec2(0.24) + hash22(id + seed * 1.73) * 0.52;
    vec2 d   = f - pos;
    float r2 = dot(d, d);
    return exp(-r2 * 52.0) * smoothstep(0.72, 0.995, h);
}

// 1. M31 — Andromeda Galaxy (+ satellite elliptical companions M32 & M110)
//    Grand 74-deg inclined spiral with warm golden-ivory de Vaucouleurs bulge,
//    feathery seamless outer envelope, crisp dark molecular dust lanes on the
//    near half, and cool steel-blue outer star-forming ring/arms.
vec3 evalGalaxyM31(vec3 dir) {
    const vec3  CENTER    = vec3(-0.13962, 0.55848, -0.81778);
    const float ANG_R     = 0.240;
    const float COS_BOUND = 0.942; // generous cone (~0.34 rad) -> zero edge clip
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.88295, 0.46947, p)) {
        return vec3(0.0);
    }

    float rCone = length(p);
    float coneFade = smoothstep(1.36, 0.92, rCone);
    if (coneFade <= 0.001) return vec3(0.0);

    // Smooth extended nuclear bulge & stellar halo (never hard-clipped by disk radius!)
    float rBulge = length(vec2(p.x * 1.08, p.y * 2.15));
    float bulgeHalo = exp(-safePow(rBulge * 3.45, 0.74) * 1.85) * 0.82 * coneFade;
    float bulgeCore = exp(-rBulge * rBulge * 170.0) * 0.96;

    // Inclined thin spiral disk (~74 deg -> 3.55:1 foreshortening, smooth Gaussian edge!)
    vec2 dp = vec2(p.x, p.y * 3.55);
    float r = length(dp);
    float diskEnv = exp(-r * r * 1.85) * smoothstep(1.32, 0.42, r);

    vec3 col = vec3(1.00, 0.91, 0.74) * (bulgeHalo + bulgeCore);
    if (diskEnv > 0.001) {
        vec2 u = dp / max(r, 1e-4);
        float c2 = u.x * u.x - u.y * u.y;
        float s2 = 2.0 * u.x * u.y;
        float logR = log(r + 0.075);

        float nWarp  = galaxyFbm(dp * 3.2 + vec2(4.2, -1.9));
        float nSilk  = galaxyFbm(dp * 7.8 + vec2(nWarp * 1.8, -nWarp * 1.4));
        float warp   = (nWarp - 0.5) * 1.30 + (nSilk - 0.5) * 0.42;

        // Tightly-wound spiral arms + M31's iconic 10 kpc star-forming ring
        float phiArm = 6.8 * logR + warp;
        float armCos = c2 * cos(phiArm) + s2 * sin(phiArm);
        float arms   = safePow(saturate(armCos * 0.5 + 0.5), 1.85) * smoothstep(0.06, 0.30, r);
        float ring10 = exp(-sq((r - 0.56) * 4.8)) * (0.55 + 0.65 * nSilk);

        // Feathery multi-lane dark molecular dust lanes silhouetted cleanly across the near half (dp.y < 0)
        float phiDust1 = 6.8 * logR + 1.32 + warp * 1.15;
        float phiDust2 = 13.6 * logR + 2.40 + warp * 1.35;
        float dLane1   = smoothstep(0.22, 0.88, (c2 * cos(phiDust1) + s2 * sin(phiDust1)) * 0.5 + 0.5);
        float dLane2   = smoothstep(0.32, 0.90, (c2 * cos(phiDust2) + s2 * sin(phiDust2)) * 0.5 + 0.5);
        float dRing    = exp(-sq((r - 0.38) * 7.5)) + exp(-sq((r - 0.64) * 6.8)) * 0.85;
        float dFil     = smoothstep(0.28, 0.78, 1.0 - abs(nSilk * 2.0 - 1.0) * 0.65 + (nWarp - 0.5) * 0.4);
        float nearSide = smoothstep(0.38, -0.26, dp.y);
        float dustAbs  = saturate((dLane1 * 0.56 + dLane2 * 0.28 + dRing * 0.52) * dFil
                       * smoothstep(0.08, 0.22, r) * smoothstep(1.15, 0.32, r) * mix(0.24, 0.92, nearSide));

        // Fine pinpoint OB star clusters along the outer ring & arms (no coarse blotches!)
        float obPin = galaxyStarClusters(dp, 18.0, 17.4) * (arms * 0.65 + ring10 * 0.85) * smoothstep(0.22, 0.55, r);

        float diskBody = (0.26 + 0.64 * arms + 0.48 * ring10) * (0.68 + 0.52 * nSilk) * diskEnv;
        vec3 diskCol   = mix(vec3(0.88, 0.89, 0.94), vec3(0.56, 0.75, 0.98), smoothstep(0.20, 0.82, r));

        col += diskCol * (diskBody * 0.64) + vec3(0.82, 0.92, 1.00) * (obPin * diskEnv * 0.55);
        // Dark molecular lanes cut sharply in front of both disk and near-side bulge!
        col *= mix(1.0, 0.16, dustAbs * smoothstep(0.05, 0.16, rBulge));
    }

    // Iconic Local Group satellite elliptical companions: M32 (below core) & M110 (upper-left)
    vec2 m110D = (p - vec2(-0.24,  0.34)) * vec2(5.4, 9.2);
    vec2 m32D  = (p - vec2( 0.09, -0.24)) * vec2(12.5, 14.5);
    float m110 = (exp(-dot(m110D, m110D) * 1.45) * 0.24 + exp(-length(m110D) * 2.4) * 0.06) * coneFade;
    float m32  = (exp(-dot(m32D,  m32D)  * 2.25) * 0.36 + exp(-length(m32D)  * 3.4) * 0.07) * coneFade;
    col += vec3(0.98, 0.91, 0.78) * (m110 + m32);

    return col * 0.94;
}

// 2. M51 — Whirlpool Galaxy + NGC 5195 Companion & Tidal Bridge
//    Nearly face-on grand-design 2-arm logarithmic spiral with feathery star-cloud
//    arms, concave inner dust lanes & continuous tidal stream into golden NGC 5195.
vec3 evalGalaxyM51(vec3 dir) {
    const vec3  CENTER    = vec3(0.71964, 0.61969, -0.30985);
    const float ANG_R     = 0.145;
    const float COS_BOUND = 0.964;
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.92718, -0.37461, p)) {
        return vec3(0.0);
    }

    float coneFade = smoothstep(1.42, 0.95, length(p));
    if (coneFade <= 0.001) return vec3(0.0);

    vec2 dp = vec2(p.x, p.y * 1.15);
    float r = length(dp);
    // Smooth natural exponential feathering -> zero hard circular rim!
    float armEnv = exp(-r * r * 2.35) * smoothstep(1.18, 0.38, r);

    vec3 col = vec3(0.0);
    if (r < 1.25) {
        vec2 u = dp / max(r, 1e-4);
        float c2 = u.x * u.x - u.y * u.y;
        float s2 = 2.0 * u.x * u.y;
        float logR = log(r + 0.058);

        float nBase = galaxyFbm(dp * 4.2 + vec2(-2.7, 5.1));
        float nSilk = galaxyFbm(dp * 9.5 + vec2(nBase * 1.5, -nBase * 1.2));
        float warp  = (nBase - 0.5) * 0.72 + (nSilk - 0.5) * 0.25;

        // Twin grand-design logarithmic spiral arms (m = 2)
        float phi     = 4.55 * logR + 2.05 + warp;
        float armCos  = c2 * cos(phi) + s2 * sin(phi);
        float armCore = safePow(saturate(armCos * 0.5 + 0.5), 2.8) * smoothstep(0.05, 0.20, r);
        float armHalo = safePow(saturate(armCos * 0.5 + 0.5), 1.3) * 0.36;

        // Concave inner density-wave dark dust lanes hugging each primary spiral arm
        float phiDust = phi - 1.12;
        float dustCos = c2 * cos(phiDust) + s2 * sin(phiDust);
        float dust    = safePow(saturate(dustCos * 0.5 + 0.5), 3.1)
                      * smoothstep(0.07, 0.22, r) * smoothstep(1.05, 0.30, r) * (0.58 + 0.42 * nSilk);

        // Luminous warm ivory nucleus
        float core = exp(-r * r * 95.0) * 0.94 + exp(-r * 6.0) * 0.48;

        // Delicate pinpoint OB star-forming knots tracing the spiral ridge (zero camo blotches!)
        float obPin = galaxyStarClusters(dp, 16.0, 41.2) * armCore * smoothstep(0.14, 0.45, r) * armEnv;

        vec3 coreCol = vec3(1.00, 0.93, 0.78);
        vec3 armCol  = mix(vec3(0.84, 0.90, 0.98), vec3(0.54, 0.76, 1.00), smoothstep(0.14, 0.76, r));

        float diskRad = (armCore * 0.95 + armHalo * 0.34) * (0.66 + 0.52 * nSilk) * armEnv;
        col += coreCol * core + armCol * (diskRad * 0.76) + vec3(0.88, 0.94, 1.00) * (obPin * 0.65);
        col *= (1.0 - dust * 0.74);
    }

    // Companion galaxy NGC 5195 at outer tip of the upper-right spiral arm
    vec2 compPos = vec2(0.76, 0.54);
    vec2 compD   = (p - compPos) * vec2(3.8, 4.6);
    float rComp  = length(compD);
    if (rComp < 2.6) {
        float compCore = exp(-rComp * rComp * 6.8) * 0.74 + exp(-rComp * 2.5) * 0.28;
        col += vec3(1.00, 0.85, 0.62) * (compCore * coneFade);
    }

    // Graceful feathery tidal bridge curving smoothly from M51's outer spiral arm into NGC 5195
    vec2 bridgeA = vec2(0.54, 0.15);
    vec2 bridgeB = compPos;
    vec2 ba = bridgeB - bridgeA;
    float bt = saturate(dot(p - bridgeA, ba) / max(dot(ba, ba), 1e-4));
    vec2 arcPt = mix(bridgeA, bridgeB, bt) + vec2(ba.y, -ba.x) * (sin(bt * PI) * 0.18);
    float bridgeDist = length(p - arcPt);
    float bridgeTex  = 0.72 + 0.38 * galaxyFbm(p * 6.0 + vec2(1.4, -3.2));
    float bridgeGlow = exp(-sq(bridgeDist * 9.5)) * smoothstep(0.0, 0.32, bt) * smoothstep(1.0, 0.72, bt) * bridgeTex;
    col += mix(vec3(0.68, 0.82, 0.98), vec3(0.96, 0.86, 0.68), smoothstep(0.42, 0.95, bt)) * (bridgeGlow * 0.26 * coneFade);

    return col * 0.96;
}

// 3. M104 — Sombrero Galaxy
//    Almost edge-on (~83 deg) with a serene luminous ivory-gold spheroidal halo
//    sliced cleanly in front by a razor-sharp dark equatorial dust ring.
vec3 evalGalaxyM104(vec3 dir) {
    const vec3  CENTER    = vec3(-0.76113, 0.54081, 0.36054);
    const float ANG_R     = 0.135;
    const float COS_BOUND = 0.974;
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.97030, -0.24192, p)) {
        return vec3(0.0);
    }

    float rHalo = length(vec2(p.x * 1.12, p.y * 1.88));
    if (rHalo > 1.38) return vec3(0.0);

    float env = exp(-rHalo * rHalo * 1.55) * smoothstep(1.34, 0.42, rHalo);
    // Broad luminous spheroidal bulge + bright soft galactic core
    float halo = exp(-safePow(rHalo * 2.45, 0.68) * 1.65) * 0.76;
    float core = exp(-rHalo * rHalo * 88.0) * 0.98;

    // Razor-thin tilted equatorial disk & dark ring (slight -0.022 Y offset so front arc cuts lower core!)
    vec2 ringP = vec2(p.x, (p.y + 0.022) * 7.6);
    float rRing = length(ringP);
    float nDust = galaxyFbm(vec2(p.x * 8.5, p.y * 26.0) + vec2(3.1, -6.4));

    // Crisp bright starlit rim hugging the equatorial disk plane
    float rimGlow = exp(-sq((rRing - 0.84) * 7.2)) * smoothstep(1.20, 0.90, rRing)
                  + exp(-sq(p.y * 22.0)) * smoothstep(1.06, 0.18, abs(p.x)) * 0.44;

    // Dark opaque equatorial dust ring (strongest across the front lower arc!)
    float ringBand = smoothstep(0.54, 0.74, rRing) * smoothstep(1.06, 0.88, rRing);
    float frontArc = smoothstep(0.052, -0.014, p.y + 0.010);
    float dustAbs  = ringBand * mix(0.26, 0.94, frontArc) * (0.76 + 0.24 * nDust);

    vec3 haloCol = mix(vec3(1.00, 0.93, 0.78), vec3(0.76, 0.85, 0.96), smoothstep(0.18, 0.95, rHalo));
    vec3 rimCol  = vec3(0.86, 0.92, 1.00);

    vec3 col = (haloCol * (halo + core) + rimCol * rimGlow * 0.42) * env;
    col *= (1.0 - dustAbs);
    return col * 0.98;
}

#if END_SKY_QUALITY >= 2
// 4. M101 — Pinwheel Galaxy
//    Wide, graceful face-on multi-arm asymmetric spiral (m=2 primary + m=4 spurs)
//    high near the zenith with feathery silvery-cyan arms & fine OB star clusters.
vec3 evalGalaxyM101(vec3 dir) {
    const vec3  CENTER    = vec3(-0.02003, 0.87113, 0.49064);
    const float ANG_R     = 0.130;
    const float COS_BOUND = 0.975;
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.84805, 0.52992, p)) {
        return vec3(0.0);
    }

    vec2 dp = vec2(p.x, p.y * 1.08);
    float r = length(dp);
    if (r > 1.28) return vec3(0.0);

    // Smooth feathery radial falloff -> zero clipped circle!
    float armEnv = exp(-r * r * 2.20) * smoothstep(1.24, 0.40, r);
    vec2 asymP = dp + vec2(0.075, -0.045) * smoothstep(0.24, 1.0, r);
    float ra = length(asymP);
    vec2 u = asymP / max(ra, 1e-4);

    // Double- and quadruple-angle seamless spiral harmonics (m=2 & m=4)
    float c2 = u.x * u.x - u.y * u.y;
    float s2 = 2.0 * u.x * u.y;
    float c4 = c2 * c2 - s2 * s2;
    float s4 = 2.0 * c2 * s2;

    float logR = log(ra + 0.075);
    float n1   = galaxyFbm(asymP * 4.4 + vec2(7.3, 1.8));
    float n2   = galaxyFbm(asymP * 9.8 + vec2(-n1 * 1.5, n1 * 1.4));
    float warp = (n1 - 0.5) * 0.95 + (n2 - 0.5) * 0.30;

    float p2 = 3.55 * logR + warp;
    float p4 = 6.40 * logR + 0.85 + warp * 1.3;
    float arm2 = safePow(saturate((c2 * cos(p2) + s2 * sin(p2)) * 0.5 + 0.5), 2.35);
    float arm4 = safePow(saturate((c4 * cos(p4) + s4 * sin(p4)) * 0.5 + 0.5), 2.65) * smoothstep(0.18, 0.52, ra);

    float arms  = saturate(arm2 * 0.84 + arm4 * 0.50) * smoothstep(0.06, 0.24, ra);
    float dust  = safePow(saturate((c2 * cos(p2 - 1.15) + s2 * sin(p2 - 1.15)) * 0.5 + 0.5), 3.0)
                * smoothstep(0.10, 0.28, ra) * smoothstep(1.10, 0.35, ra) * 0.54;
    float core  = exp(-r * r * 115.0) * 0.88 + exp(-r * 6.5) * 0.36;
    float obPin = galaxyStarClusters(asymP, 17.0, 73.9) * arms * smoothstep(0.16, 0.65, ra) * armEnv;

    vec3 coreCol = vec3(1.00, 0.95, 0.84);
    vec3 armCol  = mix(vec3(0.80, 0.89, 0.98), vec3(0.56, 0.79, 1.00), smoothstep(0.18, 0.82, ra));
    vec3 col = coreCol * core + armCol * (arms * 0.86 + 0.12) * (0.64 + 0.52 * n2) * armEnv
             + vec3(0.86, 0.95, 1.00) * (obPin * 0.62);
    col *= (1.0 - dust);
    return col * 0.90;
}

// 5. M33 — Triangulum Galaxy
//    Moderately inclined airy flocculent spiral paired across the Local Group sky
//    from M31, featuring a delicate core, silky cerulean clouds & bright NGC 604 knot.
vec3 evalGalaxyM33(vec3 dir) {
    const vec3  CENTER    = vec3(0.42126, 0.28084, -0.86259);
    const float ANG_R     = 0.115;
    const float COS_BOUND = 0.980;
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.78801, -0.61566, p)) {
        return vec3(0.0);
    }

    vec2 dp = vec2(p.x, p.y * 1.62);
    float r = length(dp);
    if (r > 1.24) return vec3(0.0);

    float env = exp(-r * r * 2.35) * smoothstep(1.20, 0.36, r);
    vec2 u = dp / max(r, 1e-4);
    float c2 = u.x * u.x - u.y * u.y;
    float s2 = 2.0 * u.x * u.y;
    float logR = log(r + 0.09);

    float nCloud = galaxyFbm(dp * 4.8 + vec2(-5.4, 3.3));
    float nSilk  = galaxyFbm(dp * 10.5 + vec2(nCloud * 1.6, -nCloud * 1.1));
    float phi    = 2.65 * logR + (nCloud - 0.5) * 1.15;
    float arms   = safePow(saturate((c2 * cos(phi) + s2 * sin(phi)) * 0.5 + 0.5), 1.80) * smoothstep(0.05, 0.24, r);

    // Compact, understated core (distinct from M31's huge golden bulge)
    float core   = exp(-r * r * 140.0) * 0.58 + exp(-r * 5.2) * 0.25;
    float floc   = (0.24 + 0.78 * arms) * (0.56 + 0.68 * nSilk) * env;
    float obPin  = galaxyStarClusters(dp, 18.0, 91.5) * (arms + 0.18) * env;

    // Iconic giant H-II star-forming region NGC 604 in the outer northeast arm
    float ngc604 = exp(-dot(dp - vec2(-0.34, 0.28), dp - vec2(-0.34, 0.28)) * 185.0) * 0.48;

    vec3 col = vec3(0.96, 0.94, 0.86) * core
             + mix(vec3(0.74, 0.86, 0.98), vec3(0.50, 0.74, 0.96), smoothstep(0.18, 0.82, r)) * (floc * 0.64)
             + vec3(0.84, 0.94, 1.00) * (obPin * 0.48 + ngc604);
    return col * 0.88;
}

// 6. Cartwheel Galaxy (ESO 350-40)
//    Unmistakable collisional ring galaxy: blazing cool ice-blue beaded outer
//    starburst ring, warm ivory-gold inner ring/core, dark gap & wispy curved spokes.
vec3 evalGalaxyCartwheel(vec3 dir) {
    const vec3  CENTER    = vec3(0.62036, 0.42024, 0.66038);
    const float ANG_R     = 0.105;
    const float COS_BOUND = 0.982;
    vec2 p;
    if (!projectGalaxyPlane(dir, CENTER, COS_BOUND, ANG_R, 0.90631, 0.42262, p)) {
        return vec3(0.0);
    }

    vec2 dp = vec2(p.x, p.y * 1.38);
    float r = length(dp);
    if (r > 1.24) return vec3(0.0);

    float env = smoothstep(1.20, 0.86, r);
    vec2 u = dp / max(r, 1e-4);

    // Seamless m=5 wispy curved spokes via Chebyshev expansion of cos(5t), sin(5t)
    float c2 = u.x * u.x - u.y * u.y;
    float s2 = 2.0 * u.x * u.y;
    float c4 = c2 * c2 - s2 * s2;
    float s4 = 2.0 * c2 * s2;
    float c5 = c4 * u.x - s4 * u.y;
    float s5 = s4 * u.x + c4 * u.y;

    float nRing  = galaxyFbm(dp * 6.0 + vec2(2.4, -8.1));
    float nSilk  = galaxyFbm(dp * 12.5 + vec2(nRing * 1.4, -nRing * 1.2));

    // Slightly off-center warm golden-ivory inner core & inner ring (just like real Cartwheel!)
    vec2 coreP = dp - vec2(0.055, -0.035);
    float rCore = length(coreP);
    float innerCore = exp(-rCore * rCore * 145.0) * 0.90 + exp(-rCore * 8.2) * 0.28;
    float innerRing = exp(-sq((rCore - 0.22) * 14.0)) * (0.68 + 0.44 * nSilk) * 0.42;

    // Brilliant outer starburst ring with crisp starburst knots
    float ringR     = 0.76 + (nRing - 0.5) * 0.065;
    float outerHalo = exp(-sq((r - ringR) * 8.8)) * (0.58 + 0.58 * nSilk);
    float outerRim  = exp(-sq((r - ringR) * 16.5)) * (0.50 + 0.65 * nRing);
    float ringKnots = exp(-sq((r - ringR) * 13.0)) * galaxyStarClusters(dp, 20.0, 127.3);

    // Delicate, organically curved gossamer tidal spokes across the cleared interior gap
    float spokePhi  = 3.4 * r + (nRing - 0.5) * 1.35 + (nSilk - 0.5) * 0.45;
    float spokeWave = c5 * cos(spokePhi) + s5 * sin(spokePhi);
    float gapMask   = smoothstep(0.18, 0.30, r) * smoothstep(0.77, 0.62, r);
    float spokes    = safePow(saturate(spokeWave * 0.5 + 0.5), 4.2) * gapMask * (0.42 + 0.72 * nSilk);

    vec3 coreCol  = vec3(1.00, 0.90, 0.70);
    vec3 spokeCol = vec3(0.68, 0.78, 0.90);
    vec3 ringCol  = mix(vec3(0.58, 0.82, 1.00), vec3(0.92, 0.97, 1.00), saturate(outerRim * 0.65));

    vec3 col = coreCol * (innerCore + innerRing)
             + spokeCol * (spokes * 0.32)
             + ringCol * (outerHalo * 0.56 + outerRim * 0.46) * env
             + vec3(0.94, 0.98, 1.00) * (ringKnots * 0.85 * env);
    return col * 0.92;
}
#endif

vec3 evaluateEndRealGalaxies(vec3 skyDir, float eb) {
    vec3 galaxies = vec3(0.0);
    galaxies += evalGalaxyM31(skyDir);
    galaxies += evalGalaxyM51(skyDir);
    galaxies += evalGalaxyM104(skyDir);
#if END_SKY_QUALITY >= 2
    galaxies += evalGalaxyM101(skyDir);
    galaxies += evalGalaxyM33(skyDir);
    galaxies += evalGalaxyCartwheel(skyDir);
#endif
    return galaxies * eb;
}

// ------------------------------------------------------------------------------
// Equal-Angle 6-Face Cubemap Spectral Starfield (Zero Poles, Zero Horizon Seam,
// TAA-Safe Analytical Pixel-Footprint Broadening & Real Stellar Blackbody Hues)
// ------------------------------------------------------------------------------
void dirToEqualAngleCubeFace(vec3 d, out vec2 uv, out float faceId) {
    vec3 ad = abs(d);
    vec2 raw;
    if (ad.x >= ad.y && ad.x >= ad.z) {
        faceId = d.x >= 0.0 ? 0.0 : 1.0;
        raw = vec2(d.z, d.y) / max(ad.x, 1e-5);
    } else if (ad.y >= ad.x && ad.y >= ad.z) {
        faceId = d.y >= 0.0 ? 2.0 : 3.0;
        raw = vec2(d.x, d.z) / max(ad.y, 1e-5);
    } else {
        faceId = d.z >= 0.0 ? 4.0 : 5.0;
        raw = vec2(d.x, d.y) / max(ad.z, 1e-5);
    }
    uv = atan(raw) * (4.0 / PI);
}

// Real Morgan-Keenan stellar spectral palette (O/B blue-white -> A/F ivory -> K/M pale amber)
vec3 stellarSpectralColor(float t) {
    if (t < 0.14) {
        return mix(vec3(0.60, 0.78, 1.00), vec3(0.76, 0.88, 1.00), t / 0.14);
    } else if (t < 0.42) {
        return mix(vec3(0.76, 0.88, 1.00), vec3(0.97, 0.98, 1.00), (t - 0.14) / 0.28);
    } else if (t < 0.76) {
        return mix(vec3(0.97, 0.98, 1.00), vec3(1.00, 0.91, 0.74), (t - 0.42) / 0.34);
    } else {
        return mix(vec3(1.00, 0.91, 0.74), vec3(0.98, 0.72, 0.48), (t - 0.76) / 0.24);
    }
}

vec3 evalStarLayer(
    vec2 cubeUV,
    float faceId,
    float gridScale,
    float threshold,
    float baseSigmaCell,
    float brightness,
    float pixelAngle,
    float time,
    float seedOffset,
    bool allowSpikes
) {
    vec2 scaled = (cubeUV * 0.5 + 0.5) * gridScale;
    vec2 cell   = floor(scaled);
    vec2 f      = fract(scaled);

    vec2 cellSeed = cell + vec2(faceId * 313.7 + seedOffset, faceId * 179.3 - seedOffset * 0.61);
    float h = hash12(cellSeed);
    if (h <= threshold) return vec3(0.0);

    vec2 starPos = vec2(0.24) + hash22(cellSeed + vec2(17.3, 41.9)) * 0.52;
    vec2 df = f - starPos;
    float d2 = dot(df, df);

    // Analytical pixel-footprint anti-aliasing (cell angular width = (PI/2) / gridScale)
    float cellRad    = HALF_PI / gridScale;
    float pxInCell   = clamp(pixelAngle / max(cellRad, 1e-5), 0.0, 0.30);
    float sigmaEff   = sqrt(baseSigmaCell * baseSigmaCell + (0.62 * pxInCell) * (0.62 * pxInCell));
    float energyNorm = (baseSigmaCell * baseSigmaCell) / max(sigmaEff * sigmaEff, 1e-5);
    float mag        = smoothstep(threshold, 0.9995, h);
    float core       = exp(-d2 / max(2.0 * sigmaEff * sigmaEff, 1e-5)) * energyNorm * mag;

    float tSlow   = mod(time, 3600.0);
    float twinkle = 0.90 + 0.10 * sin(tSlow * (0.9 + fract(h * 67.0) * 1.4) + h * 113.0);

    float spike = 0.0;
    if (allowSpikes && h > 0.9935) {
        float spikeMask = smoothstep(0.9935, 0.9995, h);
        float wNarrow = max(sigmaEff * 0.85, 0.032);
        float wLong   = 0.165;
        float sx = exp(-abs(df.x) / wNarrow - abs(df.y) / wLong);
        float sy = exp(-abs(df.y) / wNarrow - abs(df.x) / wLong);
        spike = (sx + sy) * spikeMask * 0.24 * energyNorm;
    }

    vec3 starCol = stellarSpectralColor(fract(h * 41.73));
    return starCol * (core * brightness + spike * brightness * 0.55) * twinkle;
}

vec3 evaluateEndStarfield(vec3 skyDir, float time, float bandMask, float pixelAngle, float eb) {
    vec2 cubeUV;
    float faceId;
    dirToEqualAngleCubeFace(skyDir, cubeUV, faceId);

    vec3 stars = evalStarLayer(
        cubeUV, faceId, 44.0, 0.972, 0.058, 3.15, pixelAngle, time, 11.3, true
    );
    stars += evalStarLayer(
        cubeUV, faceId, 96.0, 0.962, 0.072, 1.35, pixelAngle, time, 53.7, false
    );
#if END_SKY_QUALITY >= 2
    vec3 dustStars = evalStarLayer(
        cubeUV, faceId, 168.0, 0.952, 0.095, 0.52, pixelAngle, time, 97.1, false
    );
    stars += dustStars * (0.42 + 0.95 * bandMask);
#endif
    return stars * eb;
}

// ------------------------------------------------------------------------------
// Restrained Deep-Space Galactic Dust Band & Faint Nebulosity (Lone Trail Palette)
// ------------------------------------------------------------------------------
vec3 evaluateEndGalacticBand(vec3 skyDir, float time, float eb, out float outBandMask) {
    const vec3 GAL_AXIS = vec3(0.35479, 0.70958, 0.60821);
    vec3 galT1 = safeNormalize(cross(vec3(0.0, 1.0, 0.0), GAL_AXIS));
    vec3 galT2 = cross(GAL_AXIS, galT1);

    float galPlane = dot(skyDir, GAL_AXIS);
    float galBand  = exp(-sq(galPlane * 3.4));
    float galSpur  = exp(-sq(dot(skyDir, safeNormalize(vec3(-0.60, 0.58, 0.55))) * 5.0)) * 0.28;
    outBandMask    = saturate(galBand + galSpur);

    if (outBandMask <= 0.015) return vec3(0.0);

    float tSlow = mod(time, 3600.0);
    vec3 streamP = vec3(dot(skyDir, galT1) * 2.35, galPlane * 7.4, dot(skyDir, galT2) * 3.15);

#if END_SKY_QUALITY >= 2
    float warp1  = fbm3D(streamP * 0.72 + vec3(tSlow * 0.0014, 0.0, -tSlow * 0.0010), 3);
    float nebMid = fbm3D(streamP * 1.32 + vec3(warp1 * 1.10, -warp1 * 0.52, tSlow * 0.0018), 4);
    float nebFin = fbm3D(streamP * 2.75 - vec3(warp1 * 0.60, tSlow * 0.0020, 0.0), 3);
    float darkRift = smoothstep(0.41, 0.67, fbm3D(streamP * 1.85 + vec3(3.1, -1.7, 2.4), 3));
#else
    float nebMid   = fbm3D(streamP * 1.25 + vec3(tSlow * 0.0014, 0.0, 0.0), 3);
    float nebFin   = valueNoise3D(streamP * 2.60);
    float darkRift = smoothstep(0.42, 0.68, fbm3D(streamP * 1.75 + vec3(3.1, -1.7, 2.4), 2));
#endif

    float wisp     = safePow(saturate(1.0 - abs(nebMid * 2.0 - 1.0)), 3.2);
    float fineDust = safePow(smoothstep(0.46, 0.86, nebFin), 2.2);
    float veil     = smoothstep(0.36, 0.82, nebMid) * 0.48;

    vec3 deepAbyss = vec3(0.018, 0.044, 0.088);
    vec3 steelMist = vec3(0.072, 0.130, 0.205);
    vec3 starIvory = vec3(0.32,  0.37,  0.44);
    vec3 amberDust = vec3(0.30,  0.23,  0.14);

    vec3 nebCol = mix(deepAbyss, steelMist, smoothstep(0.34, 0.78, nebMid));
    nebCol = mix(nebCol, amberDust, smoothstep(0.58, 0.88, nebFin) * 0.24);
    nebCol = mix(nebCol, starIvory, wisp * 0.48);

    float nebIntensity = (veil * 0.064 + wisp * 0.076 + fineDust * 0.046)
                       * outBandMask * (1.0 - darkRift * 0.88);
    return nebCol * nebIntensity * eb;
}

// ------------------------------------------------------------------------------
// Real-Time Relativistic Gravitational Lensing (Einstein Ring + Secondary Arcs)
// Exact unit-sphere Rodrigues deflection: skyDir = bhDir*cos(beta) + away*sin(beta)
// ------------------------------------------------------------------------------
vec3 applyGargantuaLensing(
    vec3 dir,
    vec3 bhDir,
    float cosBH,
    float bhAngle,
    float bhRadius,
    out float lensMagnify,
    out float lensStretch
) {
    lensMagnify = 1.0;
    lensStretch = 1.0;

    const float LENS_MAX_ANGLE = 0.52;
    if (bhAngle >= LENS_MAX_ANGLE || bhAngle <= 0.0015) {
        return dir;
    }

    float einsteinR = bhRadius * 1.54;
    float wFar = smoothstep(LENS_MAX_ANGLE, bhRadius * 1.04, bhAngle);
    wFar *= wFar;

    float deflect = (einsteinR * einsteinR / max(bhAngle, bhRadius * 0.94)) * wFar;
#if END_SKY_QUALITY == 1
    deflect = min(deflect, bhAngle * 0.92);
#elif END_SKY_QUALITY >= 3
    float strongBoost = exp(-max(bhAngle - bhRadius, 0.0) * 16.0) * 0.095 * wFar;
    deflect = min(deflect + strongBoost, 0.48);
#else
    deflect = min(deflect, 0.38);
#endif

    float beta = bhAngle - deflect;
    vec3 awayFromBH = safeNormalize(dir - bhDir * cosBH);
    vec3 lensedDir  = safeNormalize(bhDir * cos(beta) + awayFromBH * sin(beta));

    float einsteinProx = exp(-sq((bhAngle - einsteinR) / max(bhRadius * 0.55, 0.01)));
    lensMagnify = 1.0 + einsteinProx * 0.36 * smoothstep(bhRadius * 0.96, bhRadius * 1.06, bhAngle);
    lensStretch = clamp(1.0 + einsteinProx * 1.35, 1.0, 2.6);
    return lensedDir;
}

// ------------------------------------------------------------------------------
// Seamless Flow-Mapped Keplerian Differential Accretion Plasma
// Combines zero-windup rigid base swirl + 2-phase periodic Keplerian shear so
// inner plasma perpetually overtakes outer plasma with ZERO atan() seam and ZERO
// aliasing even after hours of continuous gameplay.
// ------------------------------------------------------------------------------
float sampleKeplerianPlasma(vec2 diskVec, float rNorm, float time) {
    float tMod = mod(time, 3600.0);
    // Rigid base swirl: exact divisor of 3600s (30 exact rotations per hour -> seamless wrap!)
    float baseAngle = -tMod * (TAU / 120.0);

    // 2-phase periodic flow cycle for bounded differential Keplerian shear
    const float FLOW_PERIOD = 24.0;
    float p0 = fract(tMod / FLOW_PERIOD);
    float p1 = fract(p0 + 0.5);
    float blend = 0.5 - 0.5 * cos(TAU * p0);

    float keplerRate = 1.65 / safePow(max(rNorm + 0.14, 0.14), 1.35);
    float spiralWrap = 3.10 / max(rNorm + 0.20, 0.20);

    vec2 u = diskVec / max(length(diskVec), 1e-5);

    float ang0 = baseAngle + spiralWrap - keplerRate * (p0 - 0.5) * 1.85;
    float ang1 = baseAngle + spiralWrap - keplerRate * (p1 - 0.5) * 1.85;
    float c0 = cos(ang0), s0 = sin(ang0);
    float c1 = cos(ang1), s1 = sin(ang1);
    vec2 rot0 = vec2(u.x * c0 - u.y * s0, u.x * s0 + u.y * c0);
    vec2 rot1 = vec2(u.x * c1 - u.y * s1, u.x * s1 + u.y * c1);

    // Embed seamlessly on cylinder in 3D noise space -> zero angular seam anywhere!
    vec3 q0 = vec3(rot0 * (2.4 + rNorm * 2.4), rNorm * 8.2 + p0 * 1.45);
    vec3 q1 = vec3(rot1 * (2.4 + rNorm * 2.4), rNorm * 8.2 + p1 * 1.45);

#if END_SKY_QUALITY >= 3
    float f0 = fbm3D(q0, 4);
    float f1 = fbm3D(q1, 4);
    float fine = valueNoise3D(vec3(rot0 * 3.8, rNorm * 12.0 - tMod * 0.20)) * (1.0 - blend)
               + valueNoise3D(vec3(rot1 * 3.8, rNorm * 12.0 - tMod * 0.20)) * blend;
#elif END_SKY_QUALITY == 2
    float f0 = fbm3D(q0, 3);
    float f1 = fbm3D(q1, 3);
    float fine = valueNoise3D(vec3(rot0 * 3.4, rNorm * 10.5 - tMod * 0.18)) * (1.0 - blend)
               + valueNoise3D(vec3(rot1 * 3.4, rNorm * 10.5 - tMod * 0.18)) * blend;
#else
    float f0 = fbm3D(q0, 2);
    float f1 = fbm3D(q1, 2);
    float fine = 0.5;
#endif

    float shear = mix(f0, f1, blend);
    // Silky concentric Keplerian plasma lanes drifting smoothly inward (TAA-safe spatial freq!)
    float rings = 0.68 + 0.32 * sin(rNorm * 24.0 + tMod * (TAU / 15.0) + shear * 4.4);
    float filaments = mix(0.38, 1.52, smoothstep(0.24, 0.82, shear * 0.78 + fine * 0.22));
    return filaments * rings;
}

// ------------------------------------------------------------------------------
// Relativistic Thermal-Doppler Accretion Disk Palette (Interstellar x Lone Trail)
// Approaching (-x): luminous platinum-ivory / cold silver-blue white
// Receding (+x):    rich incandescent gold-amber -> warm bronze -> steel-cyan outer rim
// Zero orchid/violet!
// ------------------------------------------------------------------------------
vec3 accretionThermalColor(float radT, float blueShift) {
    vec3 innerBlue = vec3(0.84, 0.94, 1.00);
    vec3 innerWarm = vec3(1.00, 0.86, 0.62);
    vec3 innerHot  = mix(innerWarm, innerBlue, blueShift * 0.76);

    vec3 midGold   = mix(vec3(0.92, 0.52, 0.16), vec3(0.96, 0.82, 0.58), blueShift * 0.58);
    vec3 outerRim  = mix(vec3(0.42, 0.22, 0.10), vec3(0.20, 0.40, 0.62), 0.38 + blueShift * 0.42);

    vec3 col = mix(innerHot, midGold, smoothstep(0.05, 0.42, radT));
    col      = mix(col, outerRim, smoothstep(0.42, 0.95, radT));
    return col;
}

// ------------------------------------------------------------------------------
// Dynamic Orbiting Gargantua Black Hole Compositor (Interstellar Proportions)
// Strict physical front-over-back compositing:
//   1. Event Horizon Shadow (razor-crisp pure black sphere)
//   2. Back-Side Lensed Upper & Lower Einstein Arches (sleek, high-contrast,
//      curving smoothly into the wide horizontal wings — never a puffy donut!)
//   3. Razor-Thin Relativistic Photon Ring hugging bhRadius
//   4. Bold Wide Foreground Equatorial Accretion Disk slicing cleanly IN FRONT
//      of the black shadow sphere with strong Doppler beaming & Keplerian lanes
// ------------------------------------------------------------------------------
vec3 compositeGargantuaBlackHole(
    vec3 endSky,
    vec3 dir,
    vec3 bhDir,
    float bhAngle,
    float bhRadius,
    float time,
    float pixelAngle,
    float diskLumScale,
    float eb
) {
    if (bhAngle >= 0.58) return endSky;

    // Right-handed screen-aligned local tangent basis around Gargantua
    vec3 bhRight = safeNormalize(cross(bhDir, vec3(0.0, 1.0, 0.0)));
    vec3 bhUp    = cross(bhRight, bhDir);
    vec2 bhLocal = vec2(dot(dir, bhRight), dot(dir, bhUp));

    // Iconic ~16 deg accretion plane roll with subtle graceful orbital precession
    float orbitPhase = getEndBlackHoleOrbitPhase(time);
    float tiltAng = 0.285 + 0.055 * sin(orbitPhase);
    float ct = cos(tiltAng), st = sin(tiltAng);
    vec2 dUV = vec2(bhLocal.x * ct - bhLocal.y * st,
                    bhLocal.x * st + bhLocal.y * ct);

    float aaEdge = max(pixelAngle * 1.15, 0.0014);

    // Relativistic Doppler beaming: approaching left side (-dUV.x) brighter platinum-white,
    // receding right side (+dUV.x) warmer gold-amber and dimmer (classic Interstellar asymmetry!)
    float doppler   = mix(1.48, 0.60, smoothstep(-bhRadius * 2.4, bhRadius * 2.4, dUV.x));
    float blueShift = smoothstep(bhRadius * 1.95, -bhRadius * 1.95, dUV.x);

    // 1. Razor-Crisp Event Horizon Shadow Sphere
    float eventHorizon = smoothstep(bhRadius + aaEdge, bhRadius - aaEdge, bhAngle);
    endSky = mix(endSky, vec3(0.0001, 0.0002, 0.0005), eventHorizon);

    // 2. Back-Side Lensed Upper & Lower Einstein Arches (strictly outside shadow)
    float outsideCore = smoothstep(bhRadius - aaEdge * 0.5, bhRadius + aaEdge * 1.2, bhAngle);
    // Upper arch rises gracefully over the north pole and hugs inward near the equator
    vec2  upPos     = vec2(dUV.x * 0.94, dUV.y * 1.02);
    float upR       = length(upPos);
    float upRadT    = saturate((upR - bhRadius * 1.02) / max(bhRadius * 0.95, 0.01));
    float upPeak    = exp(-sq((upR - bhRadius * 1.12) / max(bhRadius * 0.14, 0.005))) * 0.95
                    + exp(-sq((upR - bhRadius * 1.34) / max(bhRadius * 0.24, 0.008))) * 0.44;
    float upFadeOut = smoothstep(bhRadius * 2.05, bhRadius * 1.06, upR);
    float upperArch = upPeak * upFadeOut * smoothstep(-0.004, 0.022, dUV.y) * outsideCore;

    // Lower arch (far-side underside) is noticeably tighter & more delicate beneath the south rim
    vec2  loPos     = vec2(dUV.x * 0.98, dUV.y * 1.06);
    float loR       = length(loPos);
    float loRadT    = saturate((loR - bhRadius * 1.01) / max(bhRadius * 0.55, 0.01));
    float loPeak    = exp(-sq((loR - bhRadius * 1.07) / max(bhRadius * 0.095, 0.004))) * 0.68
                    + exp(-sq((loR - bhRadius * 1.18) / max(bhRadius * 0.14,  0.005))) * 0.24;
    float lowerArch = loPeak * smoothstep(bhRadius * 1.52, bhRadius * 1.03, loR)
                    * smoothstep(0.004, -0.020, dUV.y) * outsideCore;

    // Map lensed arch points into seamless Keplerian plasma flow
    vec2  archFlowV  = vec2(dUV.x, (dUV.y >= 0.0 ? 1.0 : -1.0) * max(upR - bhRadius * 0.85, 0.01) * 2.2);
    float archPlasma = sampleKeplerianPlasma(archFlowV, saturate(upRadT * 0.82), time);
    float archDopp   = mix(1.42, 0.58, smoothstep(-bhRadius * 1.5, bhRadius * 1.5, dUV.x));

    vec3 upArchCol = accretionThermalColor(saturate(upRadT * 0.82 + 0.06), blueShift);
    vec3 loArchCol = accretionThermalColor(saturate(loRadT * 0.88 + 0.10), blueShift);

    endSky += upArchCol * (upperArch * archPlasma * archDopp * 1.08 * diskLumScale);
    endSky += loArchCol * (lowerArch * archPlasma * archDopp * 0.88 * diskLumScale);

    // 3. Razor-Sharp Relativistic Photon Ring hugging bhRadius * 1.008 (keeps black core pure black!)
    float prSharp    = clamp(280.0 / max(1.0 + pixelAngle * 110.0, 1.0), 110.0, 280.0);
    float photonRing = exp(-abs(bhAngle - bhRadius * 1.008) * prSharp) * 2.65
                     + exp(-abs(bhAngle - bhRadius * 1.040) * 78.0) * 0.42;
    float prDoppler  = mix(1.32, 0.74, smoothstep(-bhRadius, bhRadius, dUV.x));
    vec3  photonCol  = mix(vec3(1.00, 0.90, 0.72), vec3(0.86, 0.95, 1.00), 0.35 + blueShift * 0.45);
    endSky += photonCol * (photonRing * prDoppler * outsideCore * diskLumScale);

    // 4. Wide Sleek Foreground Equatorial Accretion Disk (slicing boldly across front of shadow!)
    float rIn  = bhRadius * 1.06;
    float rOut = bhRadius * 4.75;
    // Slight grazing inclination (~9.5 deg -> ~5.8x vertical foreshortening for classic Interstellar ribbon!)
    vec2  eqPos    = vec2(dUV.x, (dUV.y + bhRadius * 0.03) * 5.85);
    float eqR      = length(eqPos);
    float radT     = saturate((eqR - rIn) / max(rOut - rIn, 0.01));

    // Slightly thicker at the outer turbulent flare, razor-tight at the glowing inner ISCO
    float eqThick   = mix(0.0068, 0.022, safePow(radT, 0.92));
    float eqRadial  = smoothstep(rIn * 0.86, rIn * 1.08, eqR) * smoothstep(rOut, rIn * 1.28, eqR);
    float eqWing    = exp(-sq((dUV.y + bhRadius * 0.03) / max(eqThick, 0.0025))) * eqRadial;

    // Front bridge crossing cleanly in front of the black shadow sphere (dUV.y centered slightly below 0)
    float bridgeY      = dUV.y + bhRadius * 0.14 * sqrt(saturate(1.0 - sq(dUV.x / max(bhRadius * 1.35, 0.01))));
    float bridgeThick  = mix(0.0085, 0.015, saturate(abs(dUV.x) / max(bhRadius * 1.8, 0.01)));
    float frontBridge  = exp(-sq(bridgeY / max(bridgeThick, 0.0025)))
                       * smoothstep(rOut * 0.88, bhRadius * 0.35, abs(dUV.x));

    // Combine front bridge (over shadow) + outer equatorial wings (outside shadow) seamlessly
    float wingOutside  = max(1.0 - eventHorizon, smoothstep(0.010, -0.010, dUV.y));
    float eqProfile    = max(eqWing * wingOutside, frontBridge * 0.96);

    // Sample seamless rotating Keplerian plasma along true front-arc disk coordinates
    // so horizontal streaming bands glide smoothly right across the black shadow core!
    float shadowSpan = sqrt(saturate(1.0 - sq(dUV.x / max(bhRadius * 1.55, 0.01))));
    float frontZ     = -(bhRadius * 1.35 * shadowSpan + max(0.0, -bridgeY) * 6.2 + abs(dUV.y) * 2.4);
    vec2  flowCoord  = vec2(dUV.x, frontZ);
    float flowR      = length(flowCoord);
    float flowRadT   = saturate((flowR - rIn * 0.92) / max(rOut - rIn * 0.92, 0.01));
    float eqPlasma   = sampleKeplerianPlasma(flowCoord, flowRadT, time);
    // Crisp horizontal laminar streaming highlights across the front equatorial ribbon
    float streamT    = mod(time, 3600.0);
    float frontLanes = 0.78 + 0.22 * sin(bridgeY * (24.0 / max(bhRadius, 0.02)) + streamT * (TAU / 18.0) + dUV.x * 9.0);
    eqPlasma        *= mix(1.0, frontLanes, smoothstep(bhRadius * 2.4, bhRadius * 0.6, abs(dUV.x)));

    // Inner incandescent ISCO highlight ring along the front disk edge
    float iscoBand  = exp(-sq((flowR - bhRadius * 1.24) / max(bhRadius * 0.30, 0.006))) * 0.42;
    vec3  diskCol   = accretionThermalColor(saturate(flowRadT * 0.88), blueShift);
    float eqWeight  = eqProfile * (eqPlasma + iscoBand) * doppler;

    // Physical front-over-back alpha compositing: front disk cleanly occludes shadow, lower arch & photon ring!
    float frontAlpha = saturate(frontBridge * (0.68 + 0.50 * eqPlasma) + eqWing * wingOutside * 0.56);
    endSky = endSky * (1.0 - frontAlpha * 0.90) + diskCol * (eqWeight * 1.92 * diskLumScale);

    // 5. Restrained Wide Deep-Space Gravitational Corona (strictly outside the pitch-black shadow!)
    float corona    = exp(-bhAngle * 7.2) * 0.065 * smoothstep(0.56, 0.14, bhAngle) * smoothstep(bhRadius * 0.94, bhRadius * 1.16, bhAngle);
    vec3  coronaCol = mix(vec3(0.38, 0.30, 0.20), vec3(0.16, 0.34, 0.56), 0.55 + blueShift * 0.30);
    endSky += coronaCol * (corona * eb * diskLumScale);

    return max(endSky, vec3(0.0));
}

// ------------------------------------------------------------------------------
// Master End Deep-Space Sky Evaluation
// ------------------------------------------------------------------------------
vec3 computeEndSkyColor(
    vec3 worldDir,
    vec3 skyZenith,
    vec3 skyHorizon,
    vec3 lightDir,
    float time,
    bool includeCelestials,
    float diskVisibility,
    float pixelAngle
) {
    vec3 dir = safeNormalize(worldDir);
    float eb = float(END_BRIGHTNESS);
    float safePxAngle = max(pixelAngle, 0.0008);

    // Enforce low-purple deep-space Lone Trail ink-black / Xuan-cyan sky base
    // while preserving exact X12-11 horizon fog parity when merged.
    vec3 safeZenith  = vec3(min(skyZenith.r,  skyZenith.g  * 0.85 + 0.0003 * eb), skyZenith.g,  min(skyZenith.b,  skyZenith.g  * 2.4 + 0.0004 * eb));
    vec3 safeHorizon = vec3(min(skyHorizon.r, skyHorizon.g * 0.85 + 0.0012 * eb), skyHorizon.g, min(skyHorizon.b, skyHorizon.g * 2.2 + 0.0020 * eb));
    safeZenith  = max(safeZenith,  vec3(0.0009, 0.0016, 0.0034) * eb);
    safeHorizon = max(safeHorizon, vec3(0.0056, 0.0098, 0.0180) * eb);

    vec3  bhDir    = getEndBlackHoleDir(time);
    float cosBH    = dot(dir, bhDir);
    float bhAngle  = acos(clamp(cosBH, -1.0, 1.0));
    float bhRadius = 0.068;

    // Real-time gravitational lensing deflects background stars, dust band & real galaxies
    vec3  skyDir      = dir;
    float lensMagnify = 1.0;
    float lensStretch = 1.0;
#ifdef END_BLACKHOLE
    if (includeCelestials) {
        skyDir = applyGargantuaLensing(dir, bhDir, cosBH, bhAngle, bhRadius, lensMagnify, lensStretch);
    }
#endif

    // 1. Deep Ink-Black / Xuan-Cyan Space Dome (continuous across horizon & below islands)
    float h = abs(skyDir.y);
    vec3 zenithTarget = skyDir.y >= 0.0 ? safeZenith : (safeZenith * 0.72);
    vec3 endSky = mix(safeHorizon, zenithTarget, safePow(saturate(h), 0.44));

    // Subtle cold steel-blue orbital horizon gleam
    float limbBand = exp(-abs(skyDir.y) * 8.5);
    float limbAz   = 0.78 + 0.22 * sin(skyDir.x * 2.2 - skyDir.z * 1.9);
    endSky += vec3(0.0036, 0.0070, 0.0124) * limbBand * limbAz * eb;

    // 2. Restrained Anisotropic Galactic Dust Band & Dark Molecular Rifts
    float bandMask = 0.0;
    endSky += evaluateEndGalacticBand(skyDir, time, eb, bandMask);

    if (includeCelestials) {
        // 3. Real-Universe Deep-Space Galaxies (lensed smoothly whenever Gargantua passes!)
        vec3 realGalaxies = evaluateEndRealGalaxies(skyDir, eb);
        endSky += realGalaxies * lensMagnify;

        // 4. Multi-Layer Equal-Angle Spectral Starfield (lensed & AA-broadened for zero TAA flicker)
        endSky += evaluateEndStarfield(skyDir, time, bandMask, safePxAngle * lensStretch, eb) * lensMagnify;

        // 5. Orbiting Dynamic Gargantua Black Hole (or Clean Deep-Space Cold Eclipse fallback)
#ifdef END_BLACKHOLE
        float diskLumScale = mix(0.75, 1.0, saturate(diskVisibility));
        endSky = compositeGargantuaBlackHole(endSky, dir, bhDir, bhAngle, bhRadius, time, safePxAngle, diskLumScale, eb);
#else
        vec3 eclipseDir = (END_BLACKHOLE_ORBIT > 0) ? bhDir : lightDir;
        float cosE   = dot(dir, eclipseDir);
        float eAngle = acos(clamp(cosE, -1.0, 1.0));
        float eCore  = smoothstep(0.056, 0.048, eAngle);
        float eRing  = exp(-abs(eAngle - 0.058) * 68.0) * 5.2 + exp(-eAngle * 5.8) * 0.26;
        vec3  eCol   = mix(vec3(0.92, 0.96, 1.00), vec3(0.26, 0.54, 0.78), smoothstep(0.048, 0.14, eAngle));
        endSky = mix(endSky, vec3(0.0007, 0.0013, 0.0028), eCore);
        endSky += eCol * (eRing * mix(0.72, 1.0, saturate(diskVisibility)));
#endif
    }

    return max(endSky, vec3(0.0));
}

#endif // AETHERIS_END_SKY_GLSL
