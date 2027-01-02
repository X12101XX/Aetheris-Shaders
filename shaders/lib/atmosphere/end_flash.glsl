// ==============================================================================
// Aetheris Shaders — End Flash (Minecraft 1.21.9+ / 26.x Iris Exclusive)
// Deep-Space Lone Trail Cosmic Corona, Directional PBR Shading, Obsidian Rim,
// Reflection Sync, Void Forward Mie Scattering & Temporal/Exposure Guards
// ==============================================================================
#ifndef AETHERIS_END_FLASH_GLSL
#define AETHERIS_END_FLASH_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

struct EndFlashState {
    vec3  dir;          // Normalized world-space direction toward End Flash source
    float rawIntensity; // Sanitized Iris endFlashIntensity [0, 1]
    float prevRaw;      // Sanitized Iris previousEndFlashIntensity [0, 1]
    float strength;     // Scaled effective intensity (rawIntensity * END_FLASH_STRENGTH)
    float burst;        // High-energy discharge peak envelope [0, 1]
    float afterglow;    // Graceful lingering orbital ionization envelope [0, 1]
    float delta;        // Signed intensity change (rawIntensity - prevRaw)
    float transient;    // Normalized transient magnitude for TAA/exposure/shadow guards [0, 1]
    bool  hasDir;       // True when endFlashPosition has valid non-zero length
    bool  isActive;     // True when END_FLASH_EFFECTS is enabled and flash is emitting
};

float sanitizeEndFlashUnit(float v) {
    return (isnan(v) || isinf(v)) ? 0.0 : clamp(v, 0.0, 1.0);
}

EndFlashState computeEndFlashState(
    vec3 endFlashPosView,
    float rawIntensityIn,
    float prevIntensityIn,
    mat4 gbufferMVInv
) {
    EndFlashState ef;
    ef.rawIntensity = sanitizeEndFlashUnit(rawIntensityIn);
    ef.prevRaw      = sanitizeEndFlashUnit(prevIntensityIn);
    ef.delta        = ef.rawIntensity - ef.prevRaw;

    bool validPos = !any(isnan(endFlashPosView))
                 && !any(isinf(endFlashPosView))
                 && (dot(endFlashPosView, endFlashPosView) > 0.01);
    ef.hasDir = validPos;
    ef.dir    = validPos
        ? viewDirToWorld(safeNormalize(endFlashPosView), gbufferMVInv)
        : safeNormalize(vec3(0.0, 0.819, -0.574));

    float absDelta = abs(ef.delta);
    bool edgeCross = (ef.rawIntensity > 1e-4) != (ef.prevRaw > 1e-4);
    ef.transient = saturate(smoothstep(0.008, 0.14, absDelta) + (edgeCross ? 0.45 : 0.0));

    ef.strength  = 0.0;
    ef.burst     = 0.0;
    ef.afterglow = 0.0;
    ef.isActive  = false;

#ifdef END_FLASH_EFFECTS
    float userScale = max(float(END_FLASH_STRENGTH), 0.0);
    if (ef.hasDir && ef.rawIntensity > 1e-4 && userScale > 1e-4) {
        ef.isActive  = true;
        ef.strength  = ef.rawIntensity * userScale;
        // Sharp high-energy plasma surge + smooth musical ionization tail
        ef.burst     = safePow(ef.rawIntensity, 1.45);
        ef.afterglow = safePow(ef.rawIntensity, 0.78);
    }
#endif
    return ef;
}

// ------------------------------------------------------------------------------
// Deep-Space Lone Trail Palette Helpers (Electric Platinum-Ice -> Steel-Cyan
// -> Restrained Slate-Indigo; strictly avoids garish vanilla purple screen wash)
// ------------------------------------------------------------------------------
vec3 getEndFlashDirectColor(EndFlashState ef) {
    float rising = smoothstep(-0.02, 0.04, ef.delta);
    // Peak burst: crisp platinum-ivory/ice-cyan starlight; afterglow: cool steel-indigo
    vec3 afterCol = vec3(0.54, 0.76, 1.00);
    vec3 peakCol  = vec3(0.84, 0.94, 1.06);
    vec3 onsetCol = vec3(0.92, 0.98, 1.08);
    vec3 tint = mix(afterCol, peakCol, smoothstep(0.08, 0.85, ef.burst));
    tint = mix(tint, onsetCol, rising * ef.burst * 0.28);
    return tint;
}

vec3 getEndFlashAmbientColor(EndFlashState ef) {
    // Low-purple cool steel-cyan orbital ionization with only a whisper of indigo depth
    return mix(vec3(0.24, 0.42, 0.72), vec3(0.46, 0.68, 0.96), ef.burst);
}

// ------------------------------------------------------------------------------
// Sky Phenomenon: Deep-Space Gravitational Pulse / High-Energy Stellar Corona
// Uses exact local tangent-plane projection (zero polar pinching or atan seams).
// Scales gracefully across END_FLASH_QUALITY = 1 (Fast), 2 (High), 3 (Ultra).
// ------------------------------------------------------------------------------
vec3 computeEndFlashSky(vec3 worldDir, EndFlashState ef, float time, bool isReflection) {
    if (!ef.isActive) return vec3(0.0);

    vec3 dir = safeNormalize(worldDir);
    float cosAng = dot(dir, ef.dir);
    float ang = acos(clamp(cosAng, -1.0, 1.0));
    float eb = float(END_BRIGHTNESS);
    float scale = float(END_FLASH_STRENGTH) * eb;
    float burst = ef.burst;
    float glow  = ef.afterglow;
    float t = mod(time, 3600.0);

    // Restrained wide deep-space ionization aureole (kept dark away from flash!)
    float wideMask = smoothstep(-0.35, 0.96, cosAng);
    float softAureole = exp(-ang * 2.85) * (0.095 * glow + 0.135 * burst)
                      + sq(wideMask) * 0.014 * glow;
    vec3 outerCol = mix(vec3(0.22, 0.34, 0.66), vec3(0.38, 0.66, 0.96), exp(-ang * 1.8));
    vec3 skyFlash = outerCol * softAureole;

    if (ang < 0.74) {
        // Pole-safe local tangent basis centered on endFlashPosition
        vec3 refUp  = abs(ef.dir.y) > 0.94 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
        vec3 fRight = safeNormalize(cross(refUp, ef.dir));
        vec3 fUp    = safeNormalize(cross(ef.dir, fRight));
        vec2 local  = vec2(dot(dir, fRight), dot(dir, fUp));

        // Continuous orbital tilt derived smoothly from flash direction (zero jitter)
        float tilt = 0.48 * ef.dir.x - 0.36 * ef.dir.z + 0.22;
        float ct = cos(tilt);
        float st = sin(tilt);
        vec2 uv = vec2(local.x * ct - local.y * st, local.x * st + local.y * ct);

        // 1. Optical Point-Spread Singularity Core (platinum-ivory diamond center + soft halo)
        float coreR = mix(0.011, 0.029, burst);
        float core  = exp(-sq(ang / max(coreR, 0.006))) * (2.8 + 3.6 * burst) * glow;
        float psf   = 1.0 / (1.0 + safePow(ang / mix(0.024, 0.056, glow), 2.35));
        float innerHalo = psf * (0.42 + 0.78 * burst) * glow * smoothstep(0.68, 0.06, ang);

        float filamentMod = 1.0;
        float riftWarp    = 0.0;
        float shockArc    = 0.0;
        float coronaRays  = 0.0;
        float wispyVeil   = 0.0;

#if END_FLASH_QUALITY >= 2
        // Seam-free azimuthal unit vector (zero atan discontinuity across -X axis!)
        float lLen = length(uv);
        vec2 uDir = lLen > 1e-4 ? (uv / lLen) : vec2(1.0, 0.0);

        // Multi-scale organic radial coronal streamers & turbulent plasma shear
        vec2 streamP = uDir * 2.85 + vec2(t * 0.20, -t * 0.14);
        float nStream = fbm2D(streamP, 3);
        float nRays   = fbm2D(uDir * 6.2 - vec2(t * 0.26, t * 0.19) + vec2(nStream * 0.8), 3);
        float rayNeedle = safePow(smoothstep(0.30, 0.86, nRays), 1.95) * mix(0.45, 1.35, nStream);

        filamentMod = mix(0.58, 1.38, smoothstep(0.24, 0.82, nStream));
        riftWarp    = (nStream - 0.5) * 0.014 * smoothstep(0.02, 0.28, abs(uv.x));

        coronaRays = rayNeedle
                   * exp(-ang * mix(6.4, 4.1, glow))
                   * smoothstep(0.010, 0.048, ang)
                   * smoothstep(0.68, 0.14, ang)
                   * (0.65 + 1.10 * burst) * glow;

        // Gossamer broken supernova-style ionization arc (never a solid heavy bullseye ring!)
        float arcBreak   = safePow(smoothstep(0.34, 0.84, nStream), 1.75)
                         * (0.45 + 0.55 * abs(uDir.x * 0.85 + uDir.y * 0.52));
        float ringRadius = mix(0.056, 0.155, glow);
        float ringWidth  = mix(0.0048, 0.0105, glow);
        float rDist1     = abs(ang - (ringRadius + (nStream - 0.5) * 0.022 * glow));
        shockArc = exp(-sq(rDist1 / max(ringWidth, 0.003)))
                 * (0.20 + 0.36 * burst) * glow * arcBreak;

        // Feathery asymmetric nebula-plasma veil enveloping the rift
        float nCloud = fbm2D(uv * 5.2 + vec2(t * 0.08, -t * 0.06) + vec2(nStream * 0.7), 3);
        wispyVeil = smoothstep(0.34, 0.84, nCloud)
                  * exp(-length(vec2(uv.x * 3.4, uv.y * 6.8)))
                  * (0.28 + 0.42 * burst) * glow;

#if END_FLASH_QUALITY >= 3
        if (!isReflection) {
            // Ultra: razor-fine secondary ionization wisps & outer crescent filaments
            float nFine = fbm2D(uDir * 11.5 + vec2(-t * 0.32, t * 0.24), 2);
            float fineNeedles = safePow(smoothstep(0.42, 0.90, nFine), 2.4)
                              * exp(-ang * 5.2) * smoothstep(0.015, 0.07, ang) * smoothstep(0.62, 0.16, ang);
            coronaRays += fineNeedles * (0.45 + 0.65 * burst) * glow;

            // Broken outer gossamer shock-shell crescents (very delicate, never solid circles)
            float outerBreak = safePow(smoothstep(0.48, 0.88, nRays), 2.2)
                             * smoothstep(0.25, 0.85, abs(uDir.y * 0.82 - uDir.x * 0.57));
            float ringRadius2 = mix(0.115, 0.265, glow);
            float ringWidth2  = mix(0.007, 0.015, glow);
            float rDist2      = abs(ang - (ringRadius2 + (nFine - 0.5) * 0.026));
            shockArc += exp(-sq(rDist2 / max(ringWidth2, 0.004)))
                      * (0.12 + 0.20 * burst) * glow * outerBreak * smoothstep(0.66, 0.18, ang);
        }
#endif
#else
        // Fast analytical crescent halo + radial glow for LOW profile (zero FBM cost)
        float lLen = length(uv);
        vec2 uDir = lLen > 1e-4 ? (uv / lLen) : vec2(1.0, 0.0);
        float ringRadius = mix(0.058, 0.148, glow);
        float arcFade = 0.25 + 0.75 * sq(uDir.x * 0.8 + uDir.y * 0.6);
        shockArc = exp(-sq((ang - ringRadius) / 0.009)) * (0.16 + 0.28 * burst) * glow * arcFade;
#endif

        // 2. Sculpted Organic Equatorial Spacetime Rift & Delicate Polar Jet
        float riftCurve = sin(uv.x * 5.8 - t * 0.35) * 0.006 * abs(uv.x) + riftWarp;
        float riftY     = uv.y - riftCurve;
        float riftPinch = mix(0.0042, 0.0125, burst) * (1.0 + abs(uv.x) * 2.4);
        float riftLen   = mix(0.16, 0.46, glow);
        float riftEnv   = exp(-abs(riftY) / max(riftPinch, 0.0025))
                        * exp(-sq(uv.x / max(riftLen, 0.04)))
                        * smoothstep(0.64, 0.03, ang);
        float jetPinch  = mix(0.0045, 0.011, burst) * (1.0 + abs(uv.y) * 3.0);
        float jetLen    = mix(0.075, 0.19, glow);
        float polarJet  = exp(-abs(uv.x) / max(jetPinch, 0.0025))
                        * exp(-sq(uv.y / max(jetLen, 0.035)))
                        * smoothstep(0.32, 0.02, ang) * 0.30;

        // Lone Trail deep-space plasma palette:
        // Core: electric platinum-ivory -> Rift/Rays: crisp ice-cyan -> Outer filaments: slate-indigo + whisper of astral mist
        vec3 coreCol    = vec3(0.96, 1.00, 1.05);
        vec3 cyanCol    = vec3(0.50, 0.86, 1.08);
        vec3 indigoRim  = vec3(0.30, 0.46, 0.84);
        vec3 astralMist = vec3(0.42, 0.38, 0.78); // Restrained wispy outer corona accent only

        vec3 riftCol = mix(cyanCol, coreCol, exp(-abs(uv.x) * 7.5));
        vec3 arcCol  = mix(cyanCol, indigoRim, smoothstep(0.05, 0.20, ang));
        vec3 rayCol  = mix(cyanCol, mix(indigoRim, astralMist, 0.30), smoothstep(0.07, 0.32, ang));

        skyFlash += coreCol   * core;
        skyFlash += mix(cyanCol, coreCol, 0.38) * innerHalo;
        skyFlash += riftCol   * (riftEnv * (1.35 + 1.55 * burst) + polarJet * (0.72 + 0.88 * burst)) * glow * filamentMod;
        skyFlash += arcCol    * shockArc;
        skyFlash += rayCol    * coronaRays;
        skyFlash += mix(indigoRim, astralMist, 0.38) * wispyVeil;
    }

    skyFlash *= scale;
    // Softly compress peak radiance in reflections to prevent specular fireflies
    if (isReflection) {
        float peak = maxOf(skyFlash);
        if (peak > 2.6) {
            skyFlash *= (2.6 + (peak - 2.6) / (1.0 + (peak - 2.6) * 0.65)) / peak;
        }
    }
    return max(skyFlash, vec3(0.0));
}

// ------------------------------------------------------------------------------
// Atmospheric Void Mie Scattering (composite1)
// Restrained deep-space forward scattering illuminating abyssal void mist and
// distant floating-island horizons without creating a flat screen-wide wash.
// ------------------------------------------------------------------------------
vec3 computeEndFlashAtmosphericScatter(
    vec3 rayDirWorld,
    float dist,
    bool isSky,
    vec3 camPos,
    EndFlashState ef
) {
    if (!ef.isActive) return vec3(0.0);

    float cosTheta = dot(rayDirWorld, ef.dir);
    float miePhase = dualPhaseHG(cosTheta, 0.74, 0.22, 0.34);
    float eb       = float(END_BRIGHTNESS);
    float gain     = ef.strength * eb;

    // Vacuum-clean foreground; scattered glow develops across distance & abyssal void band
    float distMask = isSky ? 0.42 : smoothstep(14.0, 125.0, dist);
    // Subtle coupling with abyssal void mist below floating islands (Y < 64) and horizon band
    float endY     = camPos.y + rayDirWorld.y * min(dist, 160.0);
    float abyss    = smoothstep(76.0, 24.0, min(camPos.y, endY));
    float horiz    = exp(-abs(rayDirWorld.y) * 4.8);
    float medium   = 0.28 + 0.42 * horiz + 0.55 * abyss;

#if END_FLASH_QUALITY >= 2
    float tightAureole = safePow(saturate(cosTheta), 14.0) * 0.32 * ef.burst;
#else
    float tightAureole = safePow(saturate(cosTheta), 10.0) * 0.20 * ef.burst;
#endif

    // Cool ice-cyan forward scatter + restrained steel-indigo wide scatter
    vec3 scatterTint = mix(vec3(0.32, 0.50, 0.84), vec3(0.66, 0.88, 1.06), saturate(cosTheta * 0.65 + 0.35));
    float optical    = (1.0 - exp(-min(dist, 180.0) * 0.0042 * medium)) * distMask;
    if (isSky) {
        // Keep sky pixels crisp: only a delicate horizon/abyssal scatter tie-in
        optical = (0.045 * horiz + 0.035 * abyss) * (0.45 + 0.55 * ef.burst);
    }

    vec3 scatter = scatterTint * (miePhase * 0.24 + tightAureole) * optical * gain;
    return max(scatter, vec3(0.0));
}

// Local self-contained GGX NDF helper (keeps end_flash.glsl independent of pbr.glsl include order)
float endFlashGGX(float NdotH, float alpha) {
    float a2 = alpha * alpha;
    float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
    return a2 / max(PI * denom * denom, 1e-5);
}

// ------------------------------------------------------------------------------
// Scene Direct Shading Radiance, Obsidian Orbital Rim & Directional Ionization
// ------------------------------------------------------------------------------
vec3 getEndFlashDirectRadiance(EndFlashState ef) {
    if (!ef.isActive) return vec3(0.0);
    return getEndFlashDirectColor(ef)
         * (3.25 * ef.burst + 0.85 * ef.afterglow)
         * float(END_FLASH_STRENGTH) * float(END_BRIGHTNESS);
}

// Restrained directional sky-ionization bounce (weighted toward flash hemisphere
// so shadowed backfaces keep crisp dark contrast instead of flat screen wash).
vec3 computeEndFlashDirectionalBounce(vec3 worldSurfN, float openSkyVis, float combinedAO, EndFlashState ef) {
    if (!ef.isActive) return vec3(0.0);
    float facing = saturate(dot(worldSurfN, ef.dir) * 0.60 + 0.18);
    float scale  = (0.075 * ef.afterglow + 0.065 * ef.burst)
                 * float(END_FLASH_STRENGTH) * float(END_BRIGHTNESS);
    return getEndFlashAmbientColor(ef) * (facing * facing * scale * openSkyVis * combinedAO);
}

// Crisp orbital edge contour on dark volcanic obsidian pillars & monoliths during End Flash
vec3 computeEndFlashObsidianRim(vec3 worldSurfN, vec3 V, float openSkyVis, float combinedAO, EndFlashState ef) {
    if (!ef.isActive) return vec3(0.0);
    float NdotV = max(dot(worldSurfN, V), 0.001);
    float fres  = safePow(saturate(1.0 - NdotV), 3.1);
    float dirW  = smoothstep(-0.28, 0.72, dot(worldSurfN, ef.dir));
    float backW = safePow(saturate(dot(-V, ef.dir)), 2.2) * 0.55;
    vec3 rimCol = mix(vec3(0.46, 0.74, 1.00), vec3(0.88, 0.96, 1.06), ef.burst);
    float gain  = (0.14 * ef.afterglow + 0.24 * ef.burst)
                * float(END_FLASH_STRENGTH) * float(END_BRIGHTNESS);
    return rimCol * (fres * (dirW * 0.72 + backW + 0.12) * gain * openSkyVis * combinedAO);
}

// ------------------------------------------------------------------------------
// Reflection Environment Bounce & Water Specular Sync (deferred7 & composite)
// ------------------------------------------------------------------------------
vec3 computeEndFlashEnvBounce(vec3 worldRefl, EndFlashState ef) {
    if (!ef.isActive) return vec3(0.0);
    float hemi = saturate(dot(worldRefl, ef.dir) * 0.55 + 0.45);
    vec3 ambCol = getEndFlashAmbientColor(ef);
    return ambCol * (0.16 * sq(hemi) * ef.afterglow * float(END_FLASH_STRENGTH) * float(END_BRIGHTNESS));
}

vec3 computeEndFlashWaterGlitter(
    vec3 N,
    vec3 worldV,
    float fresnel,
    float viewDist,
    float shadowVis,
    EndFlashState ef
) {
    if (!ef.isActive) return vec3(0.0);
    float NdotL = max(dot(N, ef.dir), 0.0);
    if (NdotL <= 0.001) return vec3(0.0);

    vec3 H = safeNormalize(worldV + ef.dir);
    float NdotH = max(dot(N, H), 0.0);
    float farRough = smoothstep(24.0, 140.0, viewDist) * 0.085;
    float sharp = endFlashGGX(NdotH, 0.026 + farRough) * 0.28;
    float broad = endFlashGGX(NdotH, 0.095 + farRough * 0.8) * 0.16;
    float spec  = min((sharp + broad) * fresnel * NdotL, 14.0);
    vec3 flashRad = getEndFlashDirectColor(ef) * (2.65 * ef.burst + 0.75 * ef.afterglow)
                  * float(END_FLASH_STRENGTH) * float(END_BRIGHTNESS);
    return flashRad * spec * shadowVis;
}

// ------------------------------------------------------------------------------
// TAA Transient Guards (composite2)
// Uses endFlashIntensity & previousEndFlashIntensity to prevent ghost trails on
// flash onset/decay while keeping steady frames 100% temporally smooth.
// ------------------------------------------------------------------------------
float computeEndFlashTAARate(float curFlashRaw, float prevFlashRaw) {
#ifdef END_FLASH_EFFECTS
    float curF  = sanitizeEndFlashUnit(curFlashRaw);
    float prevF = sanitizeEndFlashUnit(prevFlashRaw);
    float delta = abs(curF - prevF);
    bool edgeCross = (curF > 1e-4) != (prevF > 1e-4);
    return saturate(smoothstep(0.006, 0.12, delta) + (edgeCross ? 0.35 : 0.0));
#else
    return 0.0;
#endif
}

float applyEndFlashTAAGamma(float curFlashRaw, float prevFlashRaw, float gamma) {
    float rate = computeEndFlashTAARate(curFlashRaw, prevFlashRaw);
    return mix(gamma, 0.84, rate * 0.65);
}

float applyEndFlashTAABlend(
    float curFlashRaw,
    float prevFlashRaw,
    float currLuma,
    float histLuma,
    float blendAlpha
) {
    float rate = computeEndFlashTAARate(curFlashRaw, prevFlashRaw);
    if (rate <= 0.001) return blendAlpha;
    float lumaShift = abs(currLuma - histLuma) / max(max(currLuma, histLuma), 0.06);
    float pixelResp = smoothstep(0.06, 0.45, lumaShift);
    float targetAlpha = mix(0.28, 0.86, pixelResp) * rate;
    return max(blendAlpha, targetAlpha);
}

#endif
