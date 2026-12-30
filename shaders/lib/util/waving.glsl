// ==============================================================================
// Aetheris Shaders — Organic Multi-Harmonic Waving Foliage & Leaves
// ==============================================================================
#ifndef AETHERIS_WAVING_GLSL
#define AETHERIS_WAVING_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

vec3 computeWindOffset(vec3 worldPos, int blockId, bool isUpperVertex, float time, float rainStrength, float skylight) {
    vec3 offset = vec3(0.0);

    // One turn per 20*TAU blocks. Dot products below count whole turns on
    // each axis, including the secondary harmonics, so the wrap is seamless.
    vec3 wp = mod(worldPos, 20.0 * TAU) * 0.05;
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
        float ph = dot(wp, vec3(37,19,33));
        float fTime = ft * tempo;

        float flickX = sin(fTime * 6.8 + ph) * 0.055 + sin(fTime * 12.4 - dot(wp, vec3(63,32,56))) * 0.028;
        float flickZ = cos(fTime * 6.1 + dot(wp, vec3(48,25,43))) * 0.050 + sin(fTime * 11.1 + dot(wp, vec3(33,17,30))) * 0.024;
        // Buoyant upward tongue stretch with subtle flickering lick
        float stretchY = (0.026 + sin(fTime * 8.5 + dot(wp, vec3(41,21,36))) * 0.044 + cos(fTime * 14.2 - ph) * 0.020)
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
    float macroGust = 0.65 + 0.35 * sin(dot(wp.xz, vec2(3,2)) - t * 0.75);

#ifdef WAVING_PLANTS
    // Ground plants & two-block-tall lower/upper halves share the exact same
    // phase/frequency at the mid-joint (10002 upper == 10003 lower) so tall
    // grass, sunflowers & rose bushes sway as one seamless stem!
    if ((blockId == 10002 && isUpperVertex) || blockId == 10003) {
        float amp = (blockId == 10003 && isUpperVertex) ? 1.42 : 1.0;
        float phase = dot(wp, vec3(18,7,15));
        float swayX = sin(t * 2.1 + phase) * 0.065 + sin(t * 3.7 + dot(wp, vec3(27,11,23))) * 0.022;
        float swayZ = cos(t * 1.85 + dot(wp, vec3(21,8,17))) * 0.055 + sin(t * 3.1 - phase) * 0.018;
        offset.x = (swayX + 0.025 * gust) * amp * strength * macroGust;
        offset.z = swayZ * amp * strength * macroGust;
    }
#endif

#ifdef WAVING_LEAVES
    // Tree canopies: 3D flutter with gentle vertical bobbing
    if (blockId == 10004) {
        float p1 = dot(wp, vec3(14,11,13));
        float p2 = dot(wp, vec3(29,18,-26));
        offset.x = (sin(t * 1.65 + p1) * 0.042 + sin(t * 3.3 + p2) * 0.014) * strength * macroGust;
        offset.y = (sin(t * 1.45 + dot(wp, vec3(18,14,17))) * 0.022 + cos(t * 2.8 + p2) * 0.008) * strength * macroGust;
        offset.z = (cos(t * 1.55 + dot(wp, vec3(13,10,12))) * 0.038 + cos(t * 3.1 - p2) * 0.012) * strength * macroGust;
    }
#endif

    return offset;
}

#endif
