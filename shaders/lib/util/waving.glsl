// ==============================================================================
// Aetheris Shaders — Organic Multi-Harmonic Waving Foliage & Leaves
// ==============================================================================
#ifndef AETHERIS_WAVING_GLSL
#define AETHERIS_WAVING_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

vec3 computeWindOffset(vec3 worldPos, int blockId, bool isUpperVertex, float time, float rainStrength, float skylight) {
    vec3 offset = vec3(0.0);

    // Periodically wrap world coordinates (period = 20*TAU) & time so float32 stays
    // crisp and seam-free even millions of blocks away from world origin.
    // All spatial frequencies below are exact multiples of 0.05 -> continuous wrap!
    vec3 wp = mod(worldPos, 20.0 * TAU);
    float ft = mod(time, 3600.0);
#ifdef DIMENSION_NETHER
    // Gentle convective cavern thermal updraft sways Crimson/Warped roots, sprouts & vines despite skylight == 0
    float skyFactor = 0.72;
#else
    float skyFactor = smoothstep(0.15, 0.9, skylight);
#endif

#ifdef FIRE_EFFECTS
    // Organic turbulent rising flame dance (works indoors, in Nether, and in The End!)
    if ((blockId == 10017 || blockId == 10018) && isUpperVertex) {
        bool isSoul = (blockId == 10018);
        float tempo = isSoul ? 0.90 : 1.0;
        float ph = wp.x * 1.85 + wp.z * 1.65 + wp.y * 0.95;
        float fTime = ft * tempo;

        float flickX = sin(fTime * 6.8 + ph) * 0.055 + sin(fTime * 12.4 - ph * 1.7) * 0.028;
        float flickZ = cos(fTime * 6.1 + ph * 1.3) * 0.050 + sin(fTime * 11.1 + ph * 0.9) * 0.024;
        // Buoyant upward tongue stretch with subtle flickering lick
        float stretchY = (0.026 + sin(fTime * 8.5 + ph * 1.1) * 0.044 + cos(fTime * 14.2 - ph) * 0.020)
                       * (isSoul ? 1.12 : 1.0);
        // Gentle wind lean when burning outdoors
        float windLean = 0.038 * (1.0 + rainStrength * 0.85) * skyFactor * WIND_STRENGTH;
        return vec3(flickX + windLean, stretchY, flickZ);
    }
#endif

    // Foliage wind blows strongly outdoors (modulated by skylight)
    float gust = 1.0 + rainStrength * 1.15;
    float strength = WIND_STRENGTH * gust * skyFactor;
    if (strength <= 0.001) return offset;

    float t = ft * (1.35 + rainStrength * 0.85);

    // Large-scale traveling wind wave across the landscape
    float macroGust = 0.65 + 0.35 * sin(wp.x * 0.15 + wp.z * 0.10 - t * 0.75);

#ifdef WAVING_PLANTS
    // Ground plants & two-block-tall lower/upper halves share the exact same
    // phase/frequency at the mid-joint (10002 upper == 10003 lower) so tall
    // grass, sunflowers & rose bushes sway as one seamless stem!
    if ((blockId == 10002 && isUpperVertex) || blockId == 10003) {
        float amp = (blockId == 10003 && isUpperVertex) ? 1.42 : 1.0;
        float phase = wp.x * 0.90 + wp.z * 0.75 + wp.y * 0.35;
        float swayX = sin(t * 2.1 + phase) * 0.065 + sin(t * 3.7 + phase * 1.5) * 0.022;
        float swayZ = cos(t * 1.85 + phase * 1.15) * 0.055 + sin(t * 3.1 - phase) * 0.018;
        offset.x = (swayX + 0.025 * gust) * amp * strength * macroGust;
        offset.z = swayZ * amp * strength * macroGust;
    }
#endif

#ifdef WAVING_LEAVES
    // Tree canopies: 3D flutter with gentle vertical bobbing
    if (blockId == 10004) {
        float p1 = wp.x * 0.70 + wp.y * 0.55 + wp.z * 0.65;
        float p2 = wp.x * 1.45 - wp.z * 1.30 + wp.y * 0.90;
        offset.x = (sin(t * 1.65 + p1) * 0.042 + sin(t * 3.3 + p2) * 0.014) * strength * macroGust;
        offset.y = (sin(t * 1.45 + p1 * 1.3) * 0.022 + cos(t * 2.8 + p2) * 0.008) * strength * macroGust;
        offset.z = (cos(t * 1.55 + p1 * 0.9) * 0.038 + cos(t * 3.1 - p2) * 0.012) * strength * macroGust;
    }
#endif

    return offset;
}

#endif
