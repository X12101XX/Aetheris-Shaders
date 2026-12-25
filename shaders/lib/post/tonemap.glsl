// ==============================================================================
// Aetheris Shaders — Filmic Tone Mapping (AgX, ACES, Reinhard, PBR Neutral)
// ==============================================================================
#ifndef AETHERIS_TONEMAP_GLSL
#define AETHERIS_TONEMAP_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

// ------------------------------------------------------------------------------
// AgX Filmic Tone Mapper (Troy Sobotka's Punchy Curve)
// Preserves golden sunsets, glowing firelight & vivid oceans without hue skew
// ------------------------------------------------------------------------------
vec3 agxDefaultContrastApprox(vec3 x) {
    vec3 x2 = x * x;
    vec3 x4 = x2 * x2;
    return + 15.5     * x4 * x2
           - 40.14    * x4 * x
           + 31.96    * x4
           - 6.868    * x2 * x
           + 0.4298   * x2
           + 0.1191   * x
           - 0.00232;
}

vec3 tonemapAgX(vec3 val) {
    const mat3 agxMat = mat3(
        0.842479062253094,  0.0423282422610123, 0.0423756549057051,
        0.0784335999999992, 0.878468636469772,  0.0784336,
        0.0792237451477643, 0.0791661274605434, 0.879142973793104
    );
    const mat3 agxMatInv = mat3(
         1.19687900512017,   -0.0528968517574562, -0.0529716355144438,
        -0.0980208811401368,  1.15190312990417,   -0.0980434501171241,
        -0.0990297440797205, -0.0989611768448433,  1.15107367264116
    );

    const float minEv = -12.47393;
    const float maxEv = 4.026069;

    vec3 c = agxMat * max(val, vec3(1e-6));
    c = clamp(log2(c), vec3(minEv), vec3(maxEv));
    c = (c - minEv) / (maxEv - minEv);
    c = max(agxDefaultContrastApprox(c), vec3(0.0));

    // Toe-protected Punchy look in AgX log-sigmoid space (canonical order before outset):
    // Keeps Nether, End, caves & Overworld night shadows rich and legible while giving
    // midtones crisp cinematic depth and smooth golden highlight roll-off.
    float cLuma = luminance(c);
    float punchPower = mix(1.0, 1.12, smoothstep(0.08, 0.50, cLuma));
    c = mix(vec3(0.0), pow(max(c, vec3(1e-7)), vec3(punchPower)), greaterThan(c, vec3(0.0)));
    float postLuma = luminance(c);
    c = max(vec3(postLuma) + (c - vec3(postLuma)) * 1.18, vec3(0.0));

    // Outset back to Rec.709 and apply AgX EOTF (~2.2) so tonemapAgX returns true
    // linear RGB matching ACES / Reinhard / PBR Neutral before final linearToSrgb.
    c = saturate(agxMatInv * c);
    return mix(vec3(0.0), pow(max(c, vec3(1e-7)), vec3(2.2)), greaterThan(c, vec3(0.0)));
}

// ------------------------------------------------------------------------------
// ACES Filmic (Fitted RRT + ODT)
// ------------------------------------------------------------------------------
vec3 tonemapACES(vec3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return saturate((x * (a * x + b)) / max(x * (c * x + d) + e, vec3(1e-5)));
}

// ------------------------------------------------------------------------------
// Luminance-Preserving Reinhard-Jodie
// ------------------------------------------------------------------------------
vec3 tonemapReinhardJodie(vec3 v) {
    float l = luminance(v);
    vec3 tv = v / (1.0 + v);
    return saturate(mix(v / (1.0 + l), tv, tv));
}

// ------------------------------------------------------------------------------
// Khronos PBR Neutral Tone Mapper (Faithful True-Color)
// ------------------------------------------------------------------------------
vec3 tonemapPBRNeutral(vec3 color) {
    const float startCompression = 0.8 - 0.04;
    const float desaturation = 0.15;

    float x = minOf(color);
    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
    color -= offset;

    float peak = maxOf(color);
    if (peak < startCompression) return saturate(color);

    const float d = 1.0 - startCompression;
    float newPeak = 1.0 - d * d / (peak + d - startCompression);
    color *= newPeak / peak;

    float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0);
    return saturate(mix(color, vec3(newPeak), g));
}

// Select active tone mapper (all operators return calibrated linear RGB in [0, 1])
vec3 applyToneMap(vec3 hdrColor) {
    vec3 exposed = max(hdrColor, vec3(0.0)) * EXPOSURE;
#if TONEMAP_OPERATOR == 0
    return tonemapAgX(exposed);
#elif TONEMAP_OPERATOR == 1
    return tonemapACES(exposed * 0.82);
#elif TONEMAP_OPERATOR == 2
    return tonemapReinhardJodie(exposed * 1.15);
#else
    return tonemapPBRNeutral(exposed * 1.04);
#endif
}

// Natural Vibrance (relative-saturation weighted so dark vivid reds/blues never clip)
vec3 applyVibrance(vec3 color, float vibrance) {
    float luma = luminance(color);
    float maxC = maxOf(color);
    float minC = minOf(color);
    float sat = (maxC - minC) / (maxC + 0.04);
    float boost = (vibrance - 1.0) * (1.0 - saturate(sat * 0.95));
    return saturate(mix(vec3(luma), color, 1.0 + boost));
}

// Triangular-PDF Dithering eliminates 8-bit night-sky banding completely
vec3 applyDither(vec3 srgbColor, vec2 pixelCoord, int frameCounter) {
    float n1 = ignTemporal(pixelCoord, frameCounter);
    float n2 = ignTemporal(pixelCoord + vec2(37.0, 17.0), frameCounter + 1);
    float triNoise = (n1 + n2 - 1.0) / 255.0;
    return saturate(srgbColor + triNoise);
}

#endif
