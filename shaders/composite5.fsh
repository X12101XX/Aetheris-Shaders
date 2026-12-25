#version 330 compatibility
/* RENDERTARGETS: 6 */
// ==============================================================================
// Aetheris Shaders — Composite Pass 5 FSH
// 3-Scale Cinema HDR Bloom (Tight Core + Medium Aura + Wide Dreamy Halo)
// + Optional Warm Kodak Film Halation & Subtle Horizontal Anamorphic Shimmer
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D colortex7;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outFinalBloom;

void main() {
#ifndef BLOOM_ENABLED
    outFinalBloom = vec4(0.0);
    return;
#else
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    // Aspect-correct resolution scale so all bloom rings span identical angles at 720p..4K
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    // Scale 1: Tight crisp fiery core from Pass 3+4
    vec4 tight = max(texture(colortex7, texcoord), vec4(0.0));

    // Scale 2 & 3: 16-tap static-IGN Vogel disk covering medium (~24px) & wide (~58px) cinema aura
    const int TAPS = 16;
    float rot = ign(gl_FragCoord.xy) * TAU;
    vec2 wideRadius = vec2(58.0 * resScale) * texel;

    vec3 medBloom = vec3(0.0);
    float medSum = 0.0;
    vec3 wideBloom = vec3(0.0);
    float wideSum = 0.0;
#ifdef CINEMATIC_HALATION
    vec3 halationAccum = vec3(0.0);
    float halSum = 0.0;
#endif

    for (int i = 0; i < TAPS; i++) {
        vec2 off = vogelDiskSample(i, TAPS, rot);
        float r2 = dot(off, off);
        vec2 uv = clamp(texcoord + off * wideRadius, vec2(0.001), vec2(0.999));
        vec4 tap = max(texture(colortex7, uv), vec4(0.0));

        float wMed  = exp(-r2 * 5.2);
        float wWide = exp(-r2 * 1.45);
        medBloom  += tap.rgb * wMed;
        medSum    += wMed;
        wideBloom += tap.rgb * wWide;
        wideSum   += wWide;

#ifdef CINEMATIC_HALATION
        // Film halation radiates exclusively from ultra-bright HDR cores (tap.a > 0)
        float wHal = exp(-r2 * 2.4);
        halationAccum += tap.rgb * min(tap.a, 1.0) * wHal;
        halSum += wHal;
#endif
    }

    medBloom  /= max(medSum, 1e-4);
    wideBloom /= max(wideSum, 1e-4);

    // Energy-conserving 3-scale physical glow (weights sum to 1.0 -> no large-area blowout)
    vec3 combined = tight.rgb * 0.36 + medBloom * 0.38 + wideBloom * 0.26;

#ifdef CINEMATIC_HALATION
    halationAccum /= max(halSum, 1e-4);
    // Warmth-adaptive Kodak 35mm emulsion halation:
    // Warm plasma/fire/lava/sun gains rich crimson-amber cinema halation while
    // cool Soul Fire & magenta End Crystals preserve electric spectral radiance!
    float halEnergy = halationAccum.r + halationAccum.g + halationAccum.b;
    float warmth = smoothstep(0.22, 0.60, halationAccum.r / max(halEnergy, 1e-4));
    vec3 halTint = mix(vec3(0.96, 0.94, 1.12), vec3(1.40, 0.44, 0.14), warmth);
    combined += halationAccum * halTint * 0.22;

    // Subtle cinema-lens horizontal anamorphic shimmer on intense HDR light cores
    const float anaOffs[3] = float[3](18.0, 42.0, 76.0);
    const float anaWts[3]  = float[3](0.54, 0.30, 0.16);
    vec3 anamorphic = vec3(0.0);
    for (int j = 0; j < 3; j++) {
        vec2 dx = vec2(anaOffs[j] * resScale * texel.x, 0.0);
        vec4 sL = max(texture(colortex7, clamp(texcoord - dx, vec2(0.001), vec2(0.999))), vec4(0.0));
        vec4 sR = max(texture(colortex7, clamp(texcoord + dx, vec2(0.001), vec2(0.999))), vec4(0.0));
        anamorphic += (sL.rgb * min(sL.a, 1.0) + sR.rgb * min(sR.a, 1.0)) * (0.5 * anaWts[j]);
    }
    combined += anamorphic * 0.15;
#endif

    if (any(isnan(combined)) || any(isinf(combined))) {
        combined = vec3(0.0);
    }
    outFinalBloom = vec4(max(combined, vec3(0.0)), 1.0);
#endif
}
