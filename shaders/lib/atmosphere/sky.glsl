// ==============================================================================
// Aetheris Shaders — Physically-Inspired Atmospheric Sky, Stars, Milky Way & Aurora
// Supports Overworld, Nether (DIMENSION_NETHER), and End (DIMENSION_END)
// ==============================================================================
#ifndef AETHERIS_SKY_GLSL
#define AETHERIS_SKY_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

struct AtmosphereParams {
    vec3 sunDir;
    vec3 moonDir;
    vec3 lightDir;       // Active shadow caster direction (sun during day, moon at night)
    vec3 directColor;    // Active direct light radiance
    vec3 skyZenith;
    vec3 skyHorizon;
    vec3 skySunsetTint;
    vec3 ambientSky;
    vec3 ambientGround;
    vec3 fogColor;
    float dayFactor;     // 1 = midday, 0 = night
    float sunsetFactor;  // Peaks cleanly during golden hour sunrise/sunset
    float nightFactor;   // 1 = deep night
    float rainFactor;
    float sunVisibility;
#ifdef DIMENSION_NETHER
    vec3 netherLavaGlow; // Altitude-modulated molten lava-sea upward bounce radiance
    vec3 netherMistCol;  // 3D volumetric cavern mist base radiance
    vec3 netherKeyCol;   // Sculptural primary cavern relief light
    vec3 netherRimCol;   // Complementary fantasy cool/mystic rim fill
    vec3 netherAuroraA;  // Lower ethereal sky veil / spore mist accent
    vec3 netherAuroraB;  // Upper ethereal sky veil / astral accent
    float netherSoulWeight;
    float netherWarpedWeight;
    float netherCrimsonWeight;
    float netherBasaltWeight;
    float netherWastesWeight;
#endif
};

#ifdef DIMENSION_NETHER
struct NetherMood {
    vec3  zenith;
    vec3  horizon;
    vec3  mistCol;
    vec3  lavaGlow;
    vec3  ambientUpper;
    vec3  ambientLower;
    vec3  keyLightCol;
    vec3  rimLightCol;
    vec3  auroraA;
    vec3  auroraB;
    float wastesWeight;
    float crimsonWeight;
    float warpedWeight;
    float soulWeight;
    float basaltWeight;
};

// Smooth 5-biome fantasy Nether palette derived continuously from Minecraft's
// biome-blended fogColor (zero seams at biome borders + graceful modded fallback):
//   - Nether Wastes    (#330808): Ember Citadel (plum vault + molten amber-vermilion)
//   - Crimson Forest   (#330303): Enchanted Scarlet Grove (ruby-rose mist + honey gold)
//   - Warped Forest    (#1A051A): Astral Dreamwood (royal amethyst + bioluminescent aqua)
//   - Soul Sand Valley (#1B4745): Ethereal Spirit Cavern (spectral aquamarine + sapphire)
//   - Basalt Deltas    (#685F70): Volcanic Obsidian Cathedral (silver-ash + molten gold)
NetherMood computeNetherMood(vec3 vanillaFogSrgb) {
    float nb = float(NETHER_BRIGHTNESS);
    NetherMood m;

    // Default / Wastes palette ("Ember Citadel" — deep moody volcanic shadows so real RT lava/fire pop!)
    vec3 wastesZenith   = vec3(0.022, 0.006, 0.012);
    vec3 wastesHorizon  = vec3(0.068, 0.018, 0.010);
    vec3 wastesMist     = vec3(0.058, 0.016, 0.010);
    vec3 wastesLava     = vec3(0.36,  0.11,  0.022);
    vec3 wastesAmbUp    = vec3(0.11,  0.062, 0.068);
    vec3 wastesAmbLo    = vec3(0.18,  0.075, 0.036);
    vec3 wastesKey      = vec3(0.18,  0.095, 0.055);
    vec3 wastesRim      = vec3(0.075, 0.042, 0.125);
    vec3 wastesAurA     = vec3(0.68,  0.22,  0.055);
    vec3 wastesAurB     = vec3(0.48,  0.10,  0.20);

    m.zenith        = wastesZenith  * nb;
    m.horizon       = wastesHorizon * nb;
    m.mistCol       = wastesMist    * nb;
    m.lavaGlow      = wastesLava    * nb;
    m.ambientUpper  = wastesAmbUp   * nb;
    m.ambientLower  = wastesAmbLo   * nb;
    m.keyLightCol   = wastesKey     * nb;
    m.rimLightCol   = wastesRim     * nb;
    m.auroraA       = wastesAurA    * nb;
    m.auroraB       = wastesAurB    * nb;
    m.wastesWeight  = 1.0;
    m.crimsonWeight = 0.0;
    m.warpedWeight  = 0.0;
    m.soulWeight    = 0.0;
    m.basaltWeight  = 0.0;

#ifdef NETHER_BIOME_ATMOSPHERE
    vec3 rawFog = max(vanillaFogSrgb, vec3(0.0001));
    float maxC  = maxOf(rawFog);
    if (maxC > 0.005) {
        float minC = minOf(rawFog);
        float sat  = (maxC - minC) / max(maxC, 0.001);
        vec3  c    = rawFog / max(maxC, 0.001);

        // Continuous, overlap-safe biome weights matching vanilla Minecraft Nether fog colors
        float wBasalt  = smoothstep(0.45, 0.22, sat) * smoothstep(0.18, 0.32, maxC);
        float wSoul    = smoothstep(0.56, 0.85, min(c.g, c.b)) * smoothstep(0.68, 0.45, c.r) * (1.0 - wBasalt);
        float wWarped  = smoothstep(0.35, 0.80, min(c.r, c.b)) * smoothstep(0.50, 0.26, c.g) * (1.0 - wBasalt) * (1.0 - wSoul);
        float wCrimson = smoothstep(0.80, 0.95, c.r) * smoothstep(0.135, 0.085, max(c.g, c.b)) * (1.0 - wBasalt) * (1.0 - wWarped);
        float wWastes  = smoothstep(0.62, 0.90, c.r) * smoothstep(0.65, 0.22, c.b) * (1.0 - wCrimson) * (1.0 - wBasalt) * (1.0 - wSoul);

        float knownSum = wWastes + wCrimson + wWarped + wSoul + wBasalt;
        if (knownSum > 1.0) {
            float invSum = 1.0 / knownSum;
            wWastes  *= invSum;
            wCrimson *= invSum;
            wWarped  *= invSum;
            wSoul    *= invSum;
            wBasalt  *= invSum;
            knownSum = 1.0;
        }
        float wCustom = saturate(1.0 - knownSum);

        // Crimson Forest ("Enchanted Scarlet Grove" — deep dark crimson caverns)
        vec3 crimZenith  = vec3(0.026, 0.005, 0.012);
        vec3 crimHorizon = vec3(0.072, 0.012, 0.018);
        vec3 crimMist    = vec3(0.064, 0.013, 0.020);
        vec3 crimLava    = vec3(0.34,  0.095, 0.028);
        vec3 crimAmbUp   = vec3(0.13,  0.055, 0.072);
        vec3 crimAmbLo   = vec3(0.18,  0.068, 0.040);
        vec3 crimKey     = vec3(0.19,  0.10,  0.052);
        vec3 crimRim     = vec3(0.105, 0.032, 0.105);
        vec3 crimAurA    = vec3(0.64,  0.14,  0.26);
        vec3 crimAurB    = vec3(0.70,  0.32,  0.10);

        // Warped Forest ("Astral Dreamwood" — deep indigo-amethyst vault)
        vec3 warpZenith  = vec3(0.011, 0.006, 0.036);
        vec3 warpHorizon = vec3(0.032, 0.014, 0.064);
        vec3 warpMist    = vec3(0.024, 0.036, 0.064);
        vec3 warpLava    = vec3(0.24,  0.078, 0.115);
        vec3 warpAmbUp   = vec3(0.078, 0.11,  0.15);
        vec3 warpAmbLo   = vec3(0.105, 0.062, 0.095);
        vec3 warpKey     = vec3(0.072, 0.16,  0.155);
        vec3 warpRim     = vec3(0.12,  0.044, 0.22);
        vec3 warpAurA    = vec3(0.08,  0.64,  0.56);
        vec3 warpAurB    = vec3(0.46,  0.16,  0.72);

        // Soul Sand Valley ("Ethereal Spirit Cavern" — dark moody spirit cyan)
        vec3 soulZenith  = vec3(0.005, 0.018, 0.032);
        vec3 soulHorizon = vec3(0.016, 0.056, 0.068);
        vec3 soulMist    = vec3(0.014, 0.050, 0.062);
        vec3 soulLava    = vec3(0.20,  0.105, 0.060);
        vec3 soulAmbUp   = vec3(0.068, 0.13,  0.155);
        vec3 soulAmbLo   = vec3(0.090, 0.10,  0.11);
        vec3 soulKey     = vec3(0.068, 0.15,  0.185);
        vec3 soulRim     = vec3(0.045, 0.084, 0.195);
        vec3 soulAurA    = vec3(0.07,  0.58,  0.72);
        vec3 soulAurB    = vec3(0.20,  0.30,  0.75);

        // Basalt Deltas ("Volcanic Obsidian Cathedral" — stark obsidian ash contrast)
        vec3 basZenith   = vec3(0.014, 0.013, 0.022);
        vec3 basHorizon  = vec3(0.044, 0.038, 0.054);
        vec3 basMist     = vec3(0.040, 0.036, 0.050);
        vec3 basLava     = vec3(0.38,  0.125, 0.026);
        vec3 basAmbUp    = vec3(0.105, 0.102, 0.128);
        vec3 basAmbLo    = vec3(0.16,  0.082, 0.052);
        vec3 basKey      = vec3(0.15,  0.14,  0.168);
        vec3 basRim      = vec3(0.155, 0.064, 0.030);
        vec3 basAurA     = vec3(0.34,  0.28,  0.48);
        vec3 basAurB     = vec3(0.68,  0.26,  0.07);

        // Graceful hue-preserving custom/modded Nether biome bridge
        vec3 softChroma = mix(vec3(0.45), c, 0.68);
        vec3 custLin    = safePow(max(softChroma, vec3(0.02)), vec3(1.65));
        vec3 custNorm   = custLin / max(luminance(custLin), 0.18);
        vec3 custZenith  = custNorm * 0.038;
        vec3 custHorizon = custNorm * 0.108;
        vec3 custMist    = custNorm * 0.100;
        vec3 custLava    = mix(wastesLava, custNorm * 0.72, 0.35);
        vec3 custAmbUp   = mix(vec3(0.42), custNorm * 0.52, 0.55);
        vec3 custAmbLo   = mix(wastesAmbLo, custNorm * 0.52, 0.35);
        vec3 custKey     = mix(vec3(0.58), custNorm * 0.60, 0.45);
        vec3 custRim     = mix(wastesRim, custNorm * 0.46, 0.50);
        vec3 custAurA    = custNorm * 0.86;
        vec3 custAurB    = mix(wastesAurB, custNorm * 0.80, 0.55);

        m.zenith       = (wastesZenith  * wWastes + crimZenith  * wCrimson + warpZenith  * wWarped + soulZenith  * wSoul + basZenith  * wBasalt + custZenith  * wCustom) * nb;
        m.horizon      = (wastesHorizon * wWastes + crimHorizon * wCrimson + warpHorizon * wWarped + soulHorizon * wSoul + basHorizon * wBasalt + custHorizon * wCustom) * nb;
        m.mistCol      = (wastesMist    * wWastes + crimMist    * wCrimson + warpMist    * wWarped + soulMist    * wSoul + basMist    * wBasalt + custMist    * wCustom) * nb;
        m.lavaGlow     = (wastesLava    * wWastes + crimLava    * wCrimson + warpLava    * wWarped + soulLava    * wSoul + basLava    * wBasalt + custLava    * wCustom) * nb;
        m.ambientUpper = (wastesAmbUp   * wWastes + crimAmbUp   * wCrimson + warpAmbUp   * wWarped + soulAmbUp   * wSoul + basAmbUp   * wBasalt + custAmbUp   * wCustom) * nb;
        m.ambientLower = (wastesAmbLo   * wWastes + crimAmbLo   * wCrimson + warpAmbLo   * wWarped + soulAmbLo   * wSoul + basAmbLo   * wBasalt + custAmbLo   * wCustom) * nb;
        m.keyLightCol  = (wastesKey     * wWastes + crimKey     * wCrimson + warpKey     * wWarped + soulKey     * wSoul + basKey     * wBasalt + custKey     * wCustom) * nb;
        m.rimLightCol  = (wastesRim     * wWastes + crimRim     * wCrimson + warpRim     * wWarped + soulRim     * wSoul + basRim     * wBasalt + custRim     * wCustom) * nb;
        m.auroraA      = (wastesAurA    * wWastes + crimAurA    * wCrimson + warpAurA    * wWarped + soulAurA    * wSoul + basAurA    * wBasalt + custAurA    * wCustom) * nb;
        m.auroraB      = (wastesAurB    * wWastes + crimAurB    * wCrimson + warpAurB    * wWarped + soulAurB    * wSoul + basAurB    * wBasalt + custAurB    * wCustom) * nb;

        m.wastesWeight  = wWastes;
        m.crimsonWeight = wCrimson;
        m.warpedWeight  = wWarped;
        m.soulWeight    = wSoul;
        m.basaltWeight  = wBasalt;
    }
#endif
    return m;
}
#endif

// Iconic eye-level direction for the End Gargantua Black Hole (~24 deg elevation,
// looming majestically behind the Obsidian Pillars from the End spawn platform)
vec3 getEndBlackHoleDir() {
    return safeNormalize(vec3(-0.72, 0.41, -0.56));
}

AtmosphereParams computeAtmosphereParams(vec3 sunWorldDir, vec3 moonWorldDir, float rainStrength, float thunderStrength) {
    AtmosphereParams a;
    a.sunDir = safeNormalize(sunWorldDir);
    a.moonDir = safeNormalize(moonWorldDir);
    a.rainFactor = saturate(rainStrength);

#ifdef DIMENSION_NETHER
    float nb = float(NETHER_BRIGHTNESS);
    a.lightDir      = safeNormalize(vec3(0.56, 0.68, 0.48));
    a.directColor   = vec3(0.0);
    a.skyZenith     = vec3(0.022, 0.006, 0.012) * nb;
    a.skyHorizon    = vec3(0.068, 0.018, 0.010) * nb;
    a.skySunsetTint = vec3(0.28,  0.09,  0.022) * nb;
    a.ambientSky    = vec3(0.11,  0.062, 0.068) * nb;
    a.ambientGround = vec3(0.18,  0.075, 0.036) * nb;
    a.fogColor      = vec3(0.058, 0.016, 0.010) * nb;
    a.dayFactor     = 0.0;
    a.sunsetFactor  = 0.0;
    a.nightFactor   = 1.0;
    a.sunVisibility = 0.0;
    a.netherLavaGlow      = vec3(0.36,  0.11,  0.022) * nb;
    a.netherMistCol       = vec3(0.058, 0.016, 0.010) * nb;
    a.netherKeyCol        = vec3(0.18,  0.095, 0.055) * nb;
    a.netherRimCol        = vec3(0.075, 0.042, 0.125) * nb;
    a.netherAuroraA       = vec3(0.68,  0.22,  0.055) * nb;
    a.netherAuroraB       = vec3(0.48,  0.10,  0.20) * nb;
    a.netherSoulWeight    = 0.0;
    a.netherWarpedWeight  = 0.0;
    a.netherCrimsonWeight = 0.0;
    a.netherBasaltWeight  = 0.0;
    a.netherWastesWeight  = 1.0;
    return a;
#elif defined(DIMENSION_END)
    float eb = float(END_BRIGHTNESS);
    // Keep shadow/direct light strictly synced with Iris's End shadow map direction
    a.lightDir      = safeNormalize(sunWorldDir.y > 0.15 ? sunWorldDir : vec3(0.0, 0.819, -0.574));
    // Lone Trail / Starfield deep-space palette: crisp cool ivory-white starlight key,
    // cold steel-silver orbital ambient fill, and ink-black / Xuan-cyan cosmic void (zero violet or olive cast!)
    a.directColor   = vec3(0.96, 0.96, 0.99) * (2.55 * eb);
    a.skyZenith     = vec3(0.0010, 0.0017, 0.0036) * eb;
    a.skyHorizon    = vec3(0.0060, 0.0102, 0.0185) * eb;
    a.skySunsetTint = vec3(0.24,   0.28,   0.36)   * eb;
    a.ambientSky    = vec3(0.155,  0.178,  0.235)  * eb;
    a.ambientGround = vec3(0.072,  0.084,  0.112)  * eb;
    a.fogColor      = vec3(0.0056, 0.0096, 0.0176) * eb;
    a.dayFactor     = 0.0;
    a.sunsetFactor  = 0.0;
    a.nightFactor   = 1.0;
    a.sunVisibility = 1.0;
    return a;
#else
    // Overworld solar/lunar elevation curves
    float sunY = a.sunDir.y;
    a.dayFactor    = smoothstep(-0.08, 0.28, sunY);
    a.nightFactor  = smoothstep(0.06, -0.20, sunY);
    a.sunsetFactor = exp(-sq((sunY - 0.03) * 5.2)) * (1.0 - a.rainFactor * 0.68);
    a.sunVisibility = smoothstep(-0.06, 0.05, sunY);

    // Active shadow-casting celestial direction (matches Iris CelestialUniforms.isDay() switch at sunY == 0.0)
    bool useSun = sunY >= 0.0;
    a.lightDir = useSun ? a.sunDir : a.moonDir;

    // Rich, vibrant atmospheric sky palette (linear HDR)
    vec3 noonZenith    = vec3(0.080, 0.295, 0.920);
    vec3 noonHorizon   = vec3(0.490, 0.750, 1.000);
    vec3 sunsetZenith  = vec3(0.13, 0.17, 0.44);
    vec3 sunsetHorizon = vec3(1.18, 0.46, 0.18);
    vec3 nightZenith   = vec3(0.010, 0.020, 0.058);
    vec3 nightHorizon  = vec3(0.032, 0.058, 0.125);

    vec3 zenith = mix(nightZenith, noonZenith, a.dayFactor);
    zenith = mix(zenith, sunsetZenith, a.sunsetFactor * 0.82);

    vec3 horizon = mix(nightHorizon, noonHorizon, a.dayFactor);
    horizon = mix(horizon, sunsetHorizon, a.sunsetFactor * 0.92);

    // Storm & rain desaturation / dramatic slate clouds
    float stormDark = mix(1.0, 0.42, thunderStrength);
    vec3 rainZenith  = mix(vec3(0.024, 0.032, 0.048), vec3(0.24, 0.29, 0.36), a.dayFactor) * stormDark;
    vec3 rainHorizon = mix(vec3(0.038, 0.048, 0.066), vec3(0.42, 0.47, 0.54), a.dayFactor) * stormDark;

    a.skyZenith  = mix(zenith, rainZenith, a.rainFactor * 0.86);
    a.skyHorizon = mix(horizon, rainHorizon, a.rainFactor * 0.84);
    a.skySunsetTint = mix(vec3(1.48, 0.58, 0.19), vec3(1.28, 0.38, 0.25), smoothstep(0.06, -0.06, sunY)) * a.sunsetFactor;

    // Direct Sun / Moon Radiance (strong cinematic sunlit-vs-shadow separation!)
    vec3 noonSunColor   = vec3(1.00, 0.94, 0.85) * 7.60;
    vec3 sunsetSunColor = vec3(1.00, 0.48, 0.18) * 5.85;
    vec3 sunRadiance    = mix(sunsetSunColor, noonSunColor, smoothstep(0.02, 0.32, sunY));
    sunRadiance        *= smoothstep(0.0, 0.08, sunY);
    sunRadiance        *= mix(1.0, 0.24, a.rainFactor) * mix(1.0, 0.58, thunderStrength);

    vec3 moonRadiance = vec3(0.44, 0.65, 1.00) * 0.68 * smoothstep(0.0, 0.12, a.moonDir.y);
    moonRadiance     *= mix(1.0, 0.28, a.rainFactor);

    a.directColor = useSun ? sunRadiance : moonRadiance;

    // Grounded cool Rayleigh sky fill vs rich low ground bounce (strong dramatic shadows!)
    a.ambientSky = mix(a.skyZenith, a.skyHorizon, 0.42) * mix(0.22, 0.36, a.dayFactor);
    a.ambientSky += vec3(0.018, 0.034, 0.072) * a.nightFactor * mix(1.0, 0.65, a.rainFactor);
    a.ambientGround = mix(vec3(0.010, 0.016, 0.032), vec3(0.095, 0.084, 0.068), a.dayFactor);
    a.ambientGround = mix(a.ambientGround, vec3(0.115, 0.056, 0.032), a.sunsetFactor * 0.52);
    a.ambientGround *= mix(1.0, 0.62, a.rainFactor);

    // Atmospheric fog base color
    a.fogColor = mix(a.skyHorizon, a.skyZenith, 0.18);
    return a;
#endif
}

// ------------------------------------------------------------------------------
// Nether Biome Atmospheric Mood (5-Biome Fantasy Atmosphere synced with fogColor)
// No-op outside DIMENSION_NETHER; preserves rich readability across all biomes
// ------------------------------------------------------------------------------
AtmosphereParams applyNetherBiomeMood(AtmosphereParams a, vec3 vanillaFogSrgb) {
#ifdef DIMENSION_NETHER
    NetherMood nm = computeNetherMood(vanillaFogSrgb);
    a.skyZenith           = nm.zenith;
    a.skyHorizon          = nm.horizon;
    a.skySunsetTint       = nm.lavaGlow * 0.58;
    a.ambientSky          = nm.ambientUpper;
    a.ambientGround       = nm.ambientLower;
    a.fogColor            = nm.mistCol;
    a.netherLavaGlow      = nm.lavaGlow;
    a.netherMistCol       = nm.mistCol;
    a.netherKeyCol        = nm.keyLightCol;
    a.netherRimCol        = nm.rimLightCol;
    a.netherAuroraA       = nm.auroraA;
    a.netherAuroraB       = nm.auroraB;
    a.netherSoulWeight    = nm.soulWeight;
    a.netherWarpedWeight  = nm.warpedWeight;
    a.netherCrimsonWeight = nm.crimsonWeight;
    a.netherBasaltWeight  = nm.basaltWeight;
    a.netherWastesWeight  = nm.wastesWeight;
#endif
    return a;
}

// ------------------------------------------------------------------------------
// Twinkling Starfield & Milky Way Band (Overworld Night)
// ------------------------------------------------------------------------------
vec3 computeNightStars(vec3 dir, float time, float visibility) {
    if (visibility <= 0.001 || dir.y <= -0.02) return vec3(0.0);

    vec3 stars = vec3(0.0);
    // Gently rotate celestial dome
    float ang = 0.35;
    mat2 rot = mat2(cos(ang), -sin(ang), sin(ang), cos(ang));
    vec3 sDir = dir;
    sDir.xz = rot * sDir.xz;

    // Project onto hemisphere grid for crisp pinpoint stars
    vec2 skyUV = sDir.xz / (abs(sDir.y) + 0.35);

    // Layer 1: Bright hero stars
    vec2 cell1 = floor(skyUV * 160.0);
    vec2 f1 = fract(skyUV * 160.0) - 0.5;
    vec2 jitter1 = (hash22(cell1) - 0.5) * 0.65;
    float h1 = hash12(cell1 + 19.3);
    if (h1 > 0.986) {
        float d = length(f1 - jitter1);
        float twinkle = 0.72 + 0.28 * sin(time * (2.5 + fract(h1 * 97.0) * 4.5) + h1 * 120.0);
        float core = exp(-d * d * 190.0) * smoothstep(0.986, 0.999, h1) * twinkle;
        vec3 starCol = mix(vec3(0.70, 0.85, 1.0), vec3(1.0, 0.86, 0.65), fract(h1 * 43.1));
        stars += starCol * core * 3.8;
    }

    // Layer 2: Fine dense dust stars
    vec2 cell2 = floor(skyUV * 340.0);
    vec2 f2 = fract(skyUV * 340.0) - 0.5;
    float h2 = hash12(cell2 + 73.1);
    if (h2 > 0.975) {
        float d = length(f2);
        float core = exp(-d * d * 130.0) * smoothstep(0.975, 0.998, h2);
        vec3 starCol = mix(vec3(0.65, 0.78, 1.0), vec3(1.0, 0.92, 0.80), fract(h2 * 19.7));
        stars += starCol * core * 1.15;
    }

    // Milky Way diagonal galactic band
    float galacticPlane = dot(sDir, safeNormalize(vec3(0.62, 0.42, 0.66)));
    float band = exp(-sq(galacticPlane * 4.2));
    float dust = fbm3D(sDir * 5.5 + vec3(1.3, 2.7, 0.4), 4);
    float rift = smoothstep(0.36, 0.72, fbm3D(sDir * 11.0 + vec3(4.1, 0.8, 3.2), 3));
    vec3 milkyWay = mix(vec3(0.08, 0.12, 0.26), vec3(0.24, 0.20, 0.34), dust) * band * (0.45 + 0.55 * dust) * (1.0 - rift * 0.58);
    stars += milkyWay * 0.38;

    float horizonFade = smoothstep(0.0, 0.28, dir.y);
    return stars * visibility * horizonFade;
}

// ------------------------------------------------------------------------------
// Dynamic Aurora Borealis Curtains (Clear Cold Nights)
// ------------------------------------------------------------------------------
vec3 computeAurora(vec3 dir, float time, float visibility) {
    if (visibility <= 0.001 || dir.y <= 0.04) return vec3(0.0);

    vec3 aurora = vec3(0.0);
    vec2 p = dir.xz / (dir.y + 0.22);

    // 5 stratified ribbon steps for vivid shimmering vertical curtains
    for (int i = 0; i < 5; i++) {
        float fi = float(i) / 5.0;
        vec2 q = p * (1.22 + fi * 0.34);
        float wave = sin(q.x * 1.85 + time * 0.18 + sin(q.y * 1.35 - time * 0.13) * 1.45);
        float ribbon = exp(-abs(q.y * 0.72 + wave * 0.88 - 0.58) * 3.4);
        float rays = 0.45 + 0.55 * sin(q.x * 16.0 + wave * 5.0 + time * 0.65 + fi * 2.8);
        float fineRays = 0.70 + 0.30 * sin(q.x * 34.0 - time * 0.95 + fi * 4.1);
        float n = valueNoise2D(q * 2.2 + vec2(time * 0.08, -time * 0.05));
        float density = ribbon * rays * fineRays * smoothstep(0.24, 0.84, n);

        // Luminous emerald base rising into electric cyan & vibrant violet-magenta crown
        vec3 col = mix(vec3(0.08, 1.00, 0.56), vec3(0.14, 0.72, 1.00), fi);
        col = mix(col, vec3(0.74, 0.22, 0.98), smoothstep(0.42, 1.0, fi));
        aurora += col * density * (1.0 - fi * 0.40);
    }

    float heightMask = smoothstep(0.04, 0.26, dir.y) * smoothstep(0.95, 0.34, dir.y);
    return aurora * 0.185 * visibility * heightMask;
}

#ifdef DIMENSION_END
// ------------------------------------------------------------------------------
// Delicate Deep-Space Orbital Light Veils (Steel-Cyan -> Frost-Silver -> Pale Amber)
// Preserves Aetheris's restrained light-fantasy undertone over stark orbital cosmos
// without any garish purple/magenta cast.
// ------------------------------------------------------------------------------
vec3 computeEndVoidAurora(vec3 dir, float time, float eb) {
#ifndef END_SPACE_ATMOSPHERE
    return vec3(0.0);
#else
    if (dir.y < 0.03 || dir.y > 0.68) return vec3(0.0);
    float t = mod(time, 3600.0);
    vec2 p = dir.xz / (dir.y + 0.30);
    vec3 aura = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        float fi = float(i) * 0.25;
        vec2 q = p * (1.10 + fi * 0.34);
        float wave = sin(q.x * 1.45 - t * 0.08 + cos(q.y * 1.15 + t * 0.06) * 1.25);
        float ribbon = exp(-abs(q.y * 0.58 + wave * 0.78 + 0.32) * 4.6);
        float rays = 0.55 + 0.45 * sin(q.x * 11.5 + wave * 3.6 - t * 0.28 + fi * 2.2);
        float n = valueNoise2D(q * 1.75 + vec2(-t * 0.03, t * 0.025));
        float dens = ribbon * rays * smoothstep(0.34, 0.86, n);

        // Restrained Xuan-cyan base -> cold frost-silver -> whisper of Lone Trail pale amber
        vec3 col = mix(vec3(0.10, 0.30, 0.48), vec3(0.50, 0.64, 0.78), fi);
        col = mix(col, vec3(0.76, 0.64, 0.46), smoothstep(0.58, 1.0, fi) * 0.48);
        aura += col * dens * (1.0 - fi * 0.42);
    }
    float mask = smoothstep(0.04, 0.22, dir.y) * smoothstep(0.64, 0.28, dir.y);
    return aura * (0.036 * eb * mask);
#endif
}
#endif

// ------------------------------------------------------------------------------
// Complete Atmospheric Sky Evaluation
// ------------------------------------------------------------------------------
vec3 computeSkyColor(vec3 worldDir, AtmosphereParams a, float time, int moonPhase, bool includeCelestials, float diskVisibility) {
    vec3 dir = safeNormalize(worldDir);

#ifdef DIMENSION_NETHER
    float nb = float(NETHER_BRIGHTNESS);
    float up = saturate(dir.y);
    // Exact seamless horizon match at dir.y == 0 (dissolves distant caverns & Nether roof seamlessly!)
    vec3 netherSky = mix(a.skyHorizon, a.skyZenith, safePow(up, 0.68));

    // Below horizon: continuous molten lava-sea reflection glow for open lava vistas & cliffs
    float belowMix = smoothstep(0.0, -0.48, dir.y);
    vec3 lowerSeaCol = mix(a.skyHorizon * 0.88, a.netherLavaGlow * 0.24 + a.skyHorizon * 0.36, 0.78);
    netherSky = mix(netherSky, lowerSeaCol, belowMix);

    // Subtle warm/biome horizon luminance ribbon right along the distant cavern skyline
    float horizBelt = exp(-abs(dir.y) * 5.2);
    float azWave = 0.78 + 0.22 * sin(dir.x * 2.6 + dir.z * 2.1);
    netherSky += a.netherLavaGlow * horizBelt * azWave * (0.085 * mix(1.0, 0.45, a.netherSoulWeight + a.netherWarpedWeight * 0.6));

    // Swirling Fantasy Volcanic Ember Clouds & Spore Canopy across upper vault / Nether Roof
    if (dir.y > 0.01) {
        float t = mod(time, 3600.0);
        vec2 domeUV = dir.xz / (dir.y + 0.36);
        float warp  = fbm2D(domeUV * 1.15 + vec2(t * 0.014, -t * 0.010), 3);
        float cloud = fbm2D(domeUV * 2.10 + vec2(warp * 1.15 - t * 0.018, warp * 0.90 + t * 0.012), 4);
        float wisp  = smoothstep(0.36, 0.84, cloud);
        float rim   = safePow(saturate(1.0 - abs(cloud * 2.0 - 1.0)), 2.4);
        float domeMask = smoothstep(0.01, 0.28, dir.y);

        vec3 cloudBase = mix(a.skyZenith * 0.65, a.skyHorizon * 1.18, wisp);
        vec3 underGlow = mix(a.netherLavaGlow * 0.22, a.netherAuroraA * 0.26, saturate(a.netherWarpedWeight + a.netherSoulWeight));
        netherSky = mix(netherSky, cloudBase, wisp * 0.42 * domeMask);
        netherSky += underGlow * rim * 0.45 * domeMask;

#ifdef NETHER_BIOLUMINESCENCE
        // Ethereal Fantasy Nether Sky Veils (Astral Curtains in Warped/Soul, Ember Ribbons in Wastes/Crimson/Basalt)
        if (dir.y > 0.04) {
            vec2 p = dir.xz / (dir.y + 0.28);
            vec3 veil = vec3(0.0);
            for (int i = 0; i < 4; i++) {
                float fi = float(i) * 0.25;
                vec2 q = p * (1.15 + fi * 0.36);
                float wave   = sin(q.x * 1.65 + t * 0.14 + cos(q.y * 1.25 - t * 0.10) * 1.35);
                float ribbon = exp(-abs(q.y * 0.68 + wave * 0.84 - 0.42) * 3.6);
                float rays   = 0.48 + 0.52 * sin(q.x * 13.0 + wave * 4.5 + t * 0.52 + fi * 2.6);
                float n      = valueNoise2D(q * 2.0 + vec2(t * 0.06, -t * 0.04));
                float dens   = ribbon * rays * smoothstep(0.28, 0.85, n);
                vec3 vCol    = mix(a.netherAuroraA, a.netherAuroraB, fi);
                veil += vCol * dens * (1.0 - fi * 0.36);
            }
            float veilMask = smoothstep(0.04, 0.28, dir.y) * smoothstep(0.96, 0.35, dir.y);
            // Extra enchanting prominence in Warped Forest & Soul Sand Valley; subtle atmospheric ribbons elsewhere
            float veilGain = mix(0.075, 0.155, saturate(a.netherWarpedWeight + a.netherSoulWeight * 0.92 + a.netherCrimsonWeight * 0.35));
            netherSky += veil * veilGain * veilMask;
        }

        // Delicate twinkling high-vault glowing ember sparks & astral spores (visible on Nether Roof & open caverns)
        if (includeCelestials && dir.y > 0.06) {
            vec2 sparkUV = dir.xz / (dir.y + 0.42) + vec2(0.0, -t * 0.012);
            vec2 cell = floor(sparkUV * 95.0);
            vec2 f    = fract(sparkUV * 95.0) - 0.5;
            vec2 jit  = (hash22(cell + 13.7) - 0.5) * 0.60;
            float h   = hash12(cell + 47.3);
            if (h > 0.982) {
                float d  = length(f - jit);
                float tw = 0.62 + 0.38 * sin(t * (2.2 + fract(h * 53.0) * 3.6) + h * 110.0);
                float core = exp(-d * d * 170.0) * smoothstep(0.982, 0.999, h) * tw;
                vec3 sCol = mix(a.netherAuroraA, a.netherAuroraB, fract(h * 29.1));
                netherSky += sCol * core * 1.35 * smoothstep(0.06, 0.30, dir.y);
            }
        }
#endif
    }
    return max(netherSky, vec3(0.0));
#elif defined(DIMENSION_END)
    float eb = float(END_BRIGHTNESS);
    vec3 bhDir = getEndBlackHoleDir();
    float cosBH = dot(dir, bhDir);
    float bhAngle = acos(clamp(cosBH, -1.0, 1.0));
    float bhRadius = 0.076;

    // Subtle gravitational lensing deflection of background cosmos around Gargantua
    vec3 skyDir = dir;
#ifdef END_BLACKHOLE
    if (includeCelestials && bhAngle < 0.44 && bhAngle > 0.002) {
        float lensPull = (bhRadius * bhRadius) / max(bhAngle * bhAngle, bhRadius * bhRadius * 0.95);
        vec3 awayFromBH = safeNormalize(dir - bhDir * cosBH);
        skyDir = safeNormalize(dir - awayFromBH * (lensPull * 0.12 * smoothstep(0.44, 0.10, bhAngle)));
    }
#endif

    // 1. Deep Ink-Black / Xuan-Cyan Orbital Space Base (seamless across horizon & beneath islands)
    float h = abs(skyDir.y);
    vec3 zenithTarget = skyDir.y >= 0.0 ? a.skyZenith : (a.skyZenith * 0.72);
    vec3 endSky = mix(a.skyHorizon, zenithTarget, safePow(saturate(h), 0.44));

    // Subtle cold steel-blue orbital limb gleam hugging the distant archipelago plane
#ifdef END_SPACE_ATMOSPHERE
    float limbBand = exp(-abs(skyDir.y) * 8.5);
    float limbAz = 0.76 + 0.24 * sin(skyDir.x * 2.2 - skyDir.z * 1.9);
    endSky += vec3(0.0038, 0.0074, 0.0130) * limbBand * limbAz * eb;
#endif

    // 2. Refined Anisotropic Galactic Dust Filaments + Dark Molecular Rifts (Cold Steel-Cyan & Pale Ivory/Amber)
    vec3 galAxis = safeNormalize(vec3(0.36, 0.72, 0.59));
    vec3 galT1   = safeNormalize(cross(vec3(0.0, 1.0, 0.0), galAxis));
    vec3 galT2   = safeNormalize(cross(galAxis, galT1));
    float galPlane = dot(skyDir, galAxis);
    float galBand  = exp(-sq(galPlane * 3.3));
    float galSpur  = exp(-sq(dot(skyDir, safeNormalize(vec3(-0.62, 0.56, 0.55))) * 4.8)) * 0.32;
    float bandMask = saturate(galBand + galSpur);

#ifdef END_SPACE_ATMOSPHERE
    float spaceBandGain = 1.0;
#else
    float spaceBandGain = 0.45;
#endif
    if (bandMask > 0.015) {
        float tSlow  = mod(time, 3600.0);
        vec3 streamP = vec3(dot(skyDir, galT1) * 2.4, galPlane * 7.2, dot(skyDir, galT2) * 3.2);
        float warp1  = fbm3D(streamP * 0.75 + vec3(tSlow * 0.002, 0.0, -tSlow * 0.0015), 3);
        float nebMid = fbm3D(streamP * 1.35 + vec3(warp1 * 1.15, -warp1 * 0.55, tSlow * 0.0025), 4);
        float nebFin = fbm3D(streamP * 2.90 - vec3(warp1 * 0.65, tSlow * 0.003, 0.0), 3);
        float wisp     = safePow(saturate(1.0 - abs(nebMid * 2.0 - 1.0)), 3.2);
        float fineDust = safePow(smoothstep(0.45, 0.86, nebFin), 2.1);
        float veil     = smoothstep(0.36, 0.82, nebMid) * 0.52;
        float darkRift = smoothstep(0.42, 0.66, fbm3D(streamP * 1.85 + vec3(3.1, -1.7, 2.4), 3));

        // Lone Trail deep-space dust palette: abyssal Xuan-cyan -> cold steel -> ivory starcloud + pale amber hint
        vec3 deepAbyss = vec3(0.024, 0.054, 0.105);
        vec3 steelMist = vec3(0.085, 0.145, 0.220);
        vec3 starIvory = vec3(0.36,  0.40,  0.46);
        vec3 amberDust = vec3(0.34,  0.26,  0.16);
        vec3 nebCol = mix(deepAbyss, steelMist, smoothstep(0.34, 0.78, nebMid));
        nebCol = mix(nebCol, amberDust, smoothstep(0.58, 0.88, nebFin) * 0.28);
        nebCol = mix(nebCol, starIvory, wisp * 0.52);

        float nebIntensity = (veil * 0.072 + wisp * 0.085 + fineDust * 0.052) * bandMask * (1.0 - darkRift * 0.88) * spaceBandGain;
        endSky += nebCol * nebIntensity * eb;
    }

    // 3. Restrained Deep-Space Orbital Light Veils
    endSky += computeEndVoidAurora(skyDir, time, eb);

    // 4. Crisp 3-Layer Spectral Starfield (O/B Steel-Blue -> A/F Ivory-White -> G/K Pale Amber)
    if (includeCelestials) {
        vec2 endUV = skyDir.xz / (abs(skyDir.y) + 0.45);
        float tStar = mod(time, 3600.0);
        // Layer 1: Hero brilliant spectral stars with subtle 4-point optical diffraction
        vec2 c1 = floor(endUV * 135.0);
        vec2 f1 = fract(endUV * 135.0) - 0.5;
        vec2 j1 = (hash22(c1 + 5.1) - 0.5) * 0.62;
        float h1 = hash12(c1 + 11.7);
        if (h1 > 0.979) {
            vec2 df = f1 - j1;
            float d1 = length(df);
            float tw1 = 0.78 + 0.22 * sin(tStar * (2.0 + fract(h1 * 71.0) * 3.0) + h1 * 90.0);
            float core1 = exp(-d1 * d1 * 215.0) * smoothstep(0.979, 0.999, h1);
            float crossRays = (exp(-abs(df.x) * 52.0 - abs(df.y) * 9.5) + exp(-abs(df.y) * 52.0 - abs(df.x) * 9.5))
                            * smoothstep(0.992, 0.999, h1) * 0.34;
            float temp = fract(h1 * 37.3);
            vec3 sCol1 = mix(vec3(0.62, 0.80, 1.00), vec3(0.96, 0.97, 1.00), smoothstep(0.0, 0.55, temp));
            sCol1 = mix(sCol1, vec3(1.00, 0.84, 0.60), smoothstep(0.62, 1.0, temp));
            endSky += sCol1 * (core1 * 3.8 + crossRays * 1.75) * tw1 * eb;
        }
        // Layer 2: Crisp mid-magnitude starfield
        vec2 c2 = floor(endUV * 265.0);
        vec2 f2 = fract(endUV * 265.0) - 0.5;
        vec2 j2 = (hash22(c2 + 19.7) - 0.5) * 0.55;
        float h2 = hash12(c2 + 43.3);
        if (h2 > 0.969) {
            float d2 = length(f2 - j2);
            float core2 = exp(-d2 * d2 * 170.0) * smoothstep(0.969, 0.998, h2);
            vec3 sCol2 = mix(vec3(0.70, 0.84, 1.00), vec3(0.98, 0.94, 0.86), fract(h2 * 19.3));
            endSky += sCol2 * core2 * 1.55 * eb;
        }
        // Layer 3: Fine galactic stardust concentrated inside the dust band
        vec2 c3 = floor(endUV * 440.0);
        vec2 f3 = fract(endUV * 440.0) - 0.5;
        float h3 = hash12(c3 + 89.1);
        if (h3 > 0.956) {
            float d3 = length(f3);
            float core3 = exp(-d3 * d3 * 140.0) * smoothstep(0.956, 0.997, h3);
            endSky += vec3(0.78, 0.86, 0.96) * core3 * (0.36 + 0.95 * bandMask) * eb;
        }
    }

    // 5. Monumental Interstellar Gargantua Black Hole (Eye-Level Centerpiece — De-Purpled Lone Trail Palette)
    if (includeCelestials) {
#ifdef END_BLACKHOLE
        if (bhAngle < 0.58) {
            vec3 bhRight = safeNormalize(cross(vec3(0.0, 1.0, 0.0), bhDir));
            vec3 bhUp    = safeNormalize(cross(bhDir, bhRight));
            vec2 bhLocal = vec2(dot(dir, bhRight), dot(dir, bhUp));

            // Tilt accretion plane ~17 degrees across the sky behind the Obsidian Pillars
            vec2 dUV = vec2(bhLocal.x * 0.9563 - bhLocal.y * 0.2924,
                            bhLocal.x * 0.2924 + bhLocal.y * 0.9563);

            // Event Horizon pitch-black shadow core
            float eventHorizon = smoothstep(bhRadius * 1.03, bhRadius * 0.94, bhAngle);
            endSky = mix(endSky, vec3(0.0003, 0.0005, 0.0010), eventHorizon);

            // Equatorial foreshortened accretion disk (passes IN FRONT of lower shadow!)
            float rIn  = bhRadius * 1.10;
            float rOut = bhRadius * 4.05;
            float eqR  = length(vec2(dUV.x, dUV.y * 5.2));
            float radT = saturate((eqR - rIn) / max(rOut - rIn, 0.01));
            float eqThick = mix(0.009, 0.023, radT);
            float eqRadial = smoothstep(rIn * 0.82, rIn * 1.05, eqR) * smoothstep(rOut, rIn * 1.38, eqR);
            float eqProfile = exp(-sq(dUV.y / max(eqThick, 0.003))) * eqRadial;
            float frontMask = smoothstep(0.018, -0.008, dUV.y);
            float eqVisible = max(1.0 - eventHorizon, frontMask);

            // Gravitationally-lensed upper & lower Einstein arches bending around the poles
            float archR = length(vec2(dUV.x * 0.94, dUV.y * 1.02));
            float outsideCore = smoothstep(bhRadius * 0.92, bhRadius * 1.03, bhAngle);
            float upperArch = (exp(-abs(archR - bhRadius * 1.13) * 34.0)
                            +  exp(-abs(archR - bhRadius * 1.32) * 16.0) * 0.52)
                            * smoothstep(-0.012, 0.032, dUV.y) * outsideCore;
            float lowerArch = exp(-abs(archR - bhRadius * 1.08) * 46.0)
                            * smoothstep(0.012, -0.028, dUV.y) * outsideCore * 0.68;

            // Animated swirling Keplerian plasma filaments (zero atan(0,0) NaN risk)
            float safeDX = (abs(dUV.x) + abs(dUV.y)) > 1e-5 ? dUV.x : 1.0;
            float diskTheta = atan(dUV.y * 3.2, safeDX);
            float shear = fbm2D(vec2(eqR * 25.0 - time * 0.22, diskTheta * 1.5 + 1.35 / max(eqR, 0.04) - time * 0.35), 3);
            float fineRings = 0.65 + 0.35 * sin(eqR * 115.0 - time * 1.15 + shear * 6.0);
            float plasma = mix(0.48, 1.48, smoothstep(0.22, 0.80, shear)) * fineRings;

            // Relativistic Doppler beaming: approaching left side hotter/blue-silver, right warmer amber
            float doppler = mix(1.48, 0.64, smoothstep(-bhRadius * 2.2, bhRadius * 2.2, dUV.x));
            float blueShift = smoothstep(bhRadius * 1.6, -bhRadius * 1.6, dUV.x);

            // Interstellar / Lone Trail thermal palette: platinum-ivory ISCO -> warm amber-gold -> cold steel-cyan halo
            vec3 innerHot   = mix(vec3(1.00, 0.92, 0.78), vec3(0.88, 0.95, 1.00), blueShift * 0.60);
            vec3 midAmber   = vec3(0.88, 0.60, 0.28);
            vec3 outerSteel = vec3(0.24, 0.44, 0.68);
            vec3 diskCol    = mix(innerHot, midAmber, smoothstep(0.05, 0.50, radT));
            diskCol         = mix(diskCol, outerSteel, smoothstep(0.48, 0.96, radT));

            // Razor-sharp incandescent Photon Ring hugging the event horizon (calibrated so bloom never washes out the black shadow)
            float photonRing = exp(-abs(bhAngle - bhRadius * 1.015) * 185.0) * 3.8
                             + exp(-abs(bhAngle - bhRadius * 1.06) * 52.0) * 0.78;
            vec3 photonCol = mix(vec3(1.00, 0.94, 0.84), vec3(0.84, 0.92, 1.00), 0.45);

            // Soft wide gravitational corona halo
            float corona = exp(-bhAngle * 6.4) * 0.095 * smoothstep(0.54, 0.14, bhAngle);
            vec3 coronaCol = mix(vec3(0.42, 0.34, 0.24), vec3(0.18, 0.34, 0.56), 0.55 + blueShift * 0.30);

            // Composite front disk cleanly over black hole shadow + lensed arches & photon ring
            float diskWeight = eqProfile * eqVisible * plasma * doppler;
            float archWeight = (upperArch + lowerArch) * (0.72 + 0.45 * shear) * mix(1.26, 0.76, smoothstep(-bhRadius * 1.4, bhRadius * 1.4, dUV.x));
            vec3 archCol = mix(innerHot, midAmber, smoothstep(bhRadius * 1.05, bhRadius * 1.45, archR));

            endSky += photonCol * photonRing * (1.0 - frontMask * saturate(eqProfile * 1.4));
            endSky += archCol * archWeight * 1.65;
            endSky += diskCol * diskWeight * 2.55;
            endSky += coronaCol * corona;
        }
#else
        // Sleek high-contrast Deep-Space Cold Eclipse fallback when END_BLACKHOLE is toggled off
        float cosE = dot(dir, a.lightDir);
        float eAngle = acos(clamp(cosE, -1.0, 1.0));
        float eCore = smoothstep(0.056, 0.048, eAngle);
        float eRing = exp(-abs(eAngle - 0.058) * 68.0) * 5.6 + exp(-eAngle * 5.8) * 0.28;
        vec3 eCol = mix(vec3(0.92, 0.95, 1.00), vec3(0.28, 0.56, 0.78), smoothstep(0.048, 0.14, eAngle));
        endSky = mix(endSky, vec3(0.0008, 0.0014, 0.0030), eCore);
        endSky += eCol * eRing;
#endif
    }
    return max(endSky, vec3(0.0));
#else
    // --- Overworld Physically-Inspired Atmospheric Scattering ---
    float up = saturate(dir.y);
    // Rayleigh vertical gradient (optical depth curves smoothly toward horizon)
    float horizonCurve = safePow(1.0 - up, 3.8);
    vec3 sky = mix(a.skyZenith, a.skyHorizon, horizonCurve);

    float sunDot  = dot(dir, a.sunDir);
    float moonDot = dot(dir, a.moonDir);

    // Mie forward-scattering solar aureole (tight, warm & saturated so the blue sky is never milky-washed)
    float mieWide  = safePow(saturate(sunDot), 8.0) * 0.20;
    float mieTight = safePow(saturate(sunDot), 56.0) * 0.70;
    float mieSharp = safePow(saturate(sunDot), 420.0) * 1.85;
    vec3 mieCol = mix(vec3(1.0, 0.86, 0.62), vec3(1.0, 0.50, 0.18), a.sunsetFactor);
    float sunGlowMask = smoothstep(-0.14, 0.10, a.sunDir.y) * (1.0 - a.rainFactor * 0.82);

    sky += mieCol * (mieWide + (mieTight + mieSharp) * diskVisibility) * sunGlowMask * 0.68;

    // Warm golden-rose horizon belt centered around sun azimuth during sunrise/sunset
    float sunsetAzimuth = safePow(saturate(sunDot * 0.5 + 0.5), 2.5);
    float sunsetBand = exp(-abs(dir.y) * 5.8) * sunsetAzimuth;
    sky += a.skySunsetTint * sunsetBand * 0.72;

    // Below the horizon: stay CONTINUOUS with the horizon (and with fog color) at dir.y = 0,
    // only gently deepening toward the ground far below (no hard grey band where the sea ends)
    float belowMix = smoothstep(0.0, -0.45, dir.y);
    sky = mix(sky, mix(a.skyHorizon, a.ambientGround, 0.30) * 0.82, belowMix * 0.85);

    // Moon atmospheric halo at night
    float moonHalo = (safePow(saturate(moonDot), 18.0) * 0.16 + safePow(saturate(moonDot), 140.0) * 0.55)
                   * smoothstep(-0.08, 0.12, a.moonDir.y) * (1.0 - a.rainFactor * 0.85);
    sky += vec3(0.45, 0.65, 1.0) * moonHalo * diskVisibility;

    // Celestial objects (only for sky pixels & reflections)
    if (includeCelestials) {
        float clearSky = 1.0 - a.rainFactor * 0.92;

#ifdef NIGHT_STARS
        sky += computeNightStars(dir, time, a.nightFactor * clearSky);
#endif
#ifdef NIGHT_AURORA
        sky += computeAurora(dir, time, a.nightFactor * clearSky);
#endif

        // Crisp HDR Solar Disk with smooth limb darkening (anti-flicker bloom friendly!)
        float sunAngle = acos(clamp(sunDot, -1.0, 1.0));
        float sunRadius = 0.044;
        if (sunAngle < sunRadius * 6.5 && dir.y > -0.04) {
            float horizMask = smoothstep(-0.03, 0.03, dir.y);
            float corona = exp(-max(sunAngle - sunRadius * 0.85, 0.0) * 20.0) * smoothstep(sunRadius * 6.5, sunRadius * 0.9, sunAngle);
            vec3 coronaCol = mix(vec3(1.0, 0.84, 0.56), vec3(1.0, 0.48, 0.16), a.sunsetFactor * 0.8);
            sky += coronaCol * corona * 1.25 * clearSky * diskVisibility * horizMask * a.sunVisibility;
            if (sunAngle < sunRadius * 1.45) {
                float disk = smoothstep(sunRadius * 1.08, sunRadius * 0.72, sunAngle);
                float limb = sqrt(saturate(1.0 - sq(min(sunAngle / sunRadius, 1.0))));
                vec3 sunDiskCol = mix(vec3(1.0, 0.76, 0.44), vec3(1.0, 0.98, 0.92), limb);
                sunDiskCol = mix(sunDiskCol, vec3(1.0, 0.46, 0.16), a.sunsetFactor * 0.65);
                sky += sunDiskCol * disk * 15.5 * clearSky * diskVisibility * horizMask;
            }
        }

        // Procedural Phased Moon with Craters
        float moonAngle = acos(clamp(moonDot, -1.0, 1.0));
        float moonRadius = 0.028;
        if (moonAngle < moonRadius * 1.25 && dir.y > -0.04) {
            float mDisk = smoothstep(moonRadius, moonRadius * 0.86, moonAngle);
            // Local tangent plane on moon disk for craters & phase shading
            vec3 mRight = safeNormalize(cross(vec3(0.0, 1.0, 0.0), a.moonDir));
            vec3 mUp    = cross(a.moonDir, mRight);
            vec2 mUV    = vec2(dot(dir, mRight), dot(dir, mUp)) / moonRadius;
            float r2    = dot(mUV, mUV);
            float z     = sqrt(saturate(1.0 - r2));
            vec3 mNorm  = vec3(mUV, z);

            // Lunar craters (maria + highland albedo)
            float maria = fbm2D(mUV * 3.8 + vec2(2.4, 5.1), 4);
            float craterDetail = valueNoise2D(mUV * 12.0 + vec2(7.2, 1.9));
            float mAlbedo = mix(0.52, 1.0, smoothstep(0.32, 0.72, maria)) * (0.88 + 0.12 * craterDetail);

            // Phase lighting based on Minecraft's moonPhase (0 = full, 4 = new)
            float phaseAngle = float(moonPhase) * (TAU / 8.0);
            vec3 phaseLight = vec3(sin(phaseAngle), 0.15, cos(phaseAngle));
            float lit = smoothstep(-0.08, 0.25, dot(mNorm, safeNormalize(phaseLight)));
            float earthshine = 0.09;

            vec3 moonCol = vec3(0.84, 0.90, 1.0) * mAlbedo * (lit + earthshine) * 4.5;
            sky = mix(sky, sky * 0.15 + moonCol, mDisk * clearSky * diskVisibility * smoothstep(-0.03, 0.03, dir.y));
        }
    }

    return max(sky, vec3(0.0));
#endif
}

vec3 computeSkyColor(vec3 worldDir, AtmosphereParams a, float time, int moonPhase, bool includeCelestials) {
    return computeSkyColor(worldDir, a, time, moonPhase, includeCelestials, 1.0);
}

#endif
