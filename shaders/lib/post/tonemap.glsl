// ==============================================================================
// Aetheris Shaders — High-Expression Cinematic Tone Mapping
// (AgX High-Contrast, Cinema ACES, Hable Filmic, Khronos PBR Neutral)
// Designed for dramatic light-vs-shadow separation, smooth highlight roll-off,
// pure spectral hues (violet/cyan/amber), and toe protection (no black crush).
// ==============================================================================
#ifndef AETHERIS_TONEMAP_GLSL
#define AETHERIS_TONEMAP_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

// Shared toe-protected S-curve contrast & highlight shoulder roll-off
// Operates in display-referred normalized space [0, 1] without crushing deep shadows.
vec3 applyCinematicContrastCurve(vec3 x) {
    vec3 safe = max(x, vec3(0.0));
    float l = luminance(safe);
    if (l <= 1e-6) return vec3(0.0);

    // 1. Toe-protected lower-midtone shadow depth (leaves bottom ~6% legible)
    float shadowMask = smoothstep(0.015, 0.22, l) * (1.0 - smoothstep(0.32, 0.65, l));
    float sPow = mix(1.0, float(SHADOW_DEPTH), shadowMask);

    // 2. Pivot-centered S-curve contrast around perceptual midtone (~0.42)
    float pivot = 0.42;
    float cStr = float(CONTRAST_STRENGTH);
    float toeProtect = smoothstep(0.01, 0.16, l);
    float effContrast = mix(1.0, cStr, toeProtect);
    float ratio = l / max(pivot, 1e-4);
    float curvedL = pivot * safePow(max(ratio, 1e-6), effContrast);
    curvedL = safePow(max(curvedL, 1e-6), sPow);

    // 3. Smooth highlight shoulder roll-off (prevents harsh clipping & color banding)
    float roll = float(HIGHLIGHT_ROLLOFF);
    if (roll > 0.01) {
        float shoulder = max(curvedL - 0.55, 0.0);
        curvedL = curvedL - shoulder * (1.0 - 1.0 / (1.0 + shoulder * roll * 0.85));
    }

    curvedL = saturate(curvedL);
    float scale = curvedL / max(l, 1e-6);
    // Gentle highlight desaturation preserves hue purity into white-hot cores
    vec3 scaled = safe * scale;
    float whiteMix = smoothstep(0.82, 1.0, curvedL) * 0.22;
    return saturate(mix(scaled, vec3(curvedL), whiteMix));
}

// ------------------------------------------------------------------------------
// 0. AgX High-Contrast (Wide 18-Stop Dynamic Range, Pure Violet/Cyan/Molten Hues)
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
    // Refined Rec.709 AgX inset/outset preserving pure amethyst-violet & cyan hues
    const mat3 agxMat = mat3(
        0.856627153315983,  0.137318972929847,  0.111898212999950,
        0.0951212405381588, 0.761241990602591,  0.0767994186031903,
        0.0482516061458583, 0.101439036467562,  0.811302368396859
    );
    const mat3 agxMatInv = mat3(
         1.1271005818144368, -0.1413297634984383, -0.14132976349843826,
        -0.11060664309660323, 1.157823702216272,  -0.11060664309660294,
        -0.016493938717834573, -0.016493938717834257, 1.2519364065950405
    );

    // Balanced wide dynamic range preserves crisp middle grey (~0.45 sRGB)
    // while rolling lava rivers, sun disk & amethyst cores off smoothly
    const float minEv = -11.5;
    const float maxEv =  4.65;

    vec3 c = agxMat * max(val, vec3(1e-6));
    c = clamp(log2(max(c, vec3(1e-6))), vec3(minEv), vec3(maxEv));
    c = (c - minEv) / (maxEv - minEv);
    c = max(agxDefaultContrastApprox(c), vec3(0.0));

    // Apply toe-protected cinematic contrast & highlight roll-off in AgX log-sigmoid space
    float cLuma = luminance(c);
    float toeProtect = smoothstep(0.015, 0.22, cLuma);
    float shadowMask = toeProtect * (1.0 - smoothstep(0.32, 0.68, cLuma));
    float sExp = mix(1.0, float(SHADOW_DEPTH) * 0.92 + 0.08, shadowMask);
    float cCtr = mix(1.0, float(CONTRAST_STRENGTH), toeProtect);
    const float agxPivot = 0.44;
    vec3 ratio = max(c / agxPivot, vec3(1e-6));
    c = mix(vec3(0.0), agxPivot * pow(ratio, vec3(cCtr * sExp)), greaterThan(c, vec3(0.0)));

    // Smooth asymptotic highlight shoulder toward pure 1.0 (no grey clipping on clouds!)
    float roll = float(HIGHLIGHT_ROLLOFF);
    if (roll > 0.01) {
        vec3 over = max(c - 0.76, vec3(0.0));
        float span = 0.24 * clamp(roll, 0.45, 2.0);
        c = min(c, vec3(0.76)) + 0.24 * tanh(over / max(span, 0.05));
    }

    // Gentle saturation punch in AgX space keeps colored light bounces rich
    float postLuma = luminance(c);
    c = max(vec3(postLuma) + (c - vec3(postLuma)) * 1.18, vec3(0.0));

    // Outset back to Rec.709 and apply AgX EOTF (~2.2) to return true linear RGB
    c = saturate(agxMatInv * c);
    return mix(vec3(0.0), pow(max(c, vec3(1e-7)), vec3(2.2)), greaterThan(c, vec3(0.0)));
}

// ------------------------------------------------------------------------------
// 1. Cinema ACES (Fitted RRT+ODT with Blue-Violet Gamut Protection)
// ------------------------------------------------------------------------------
vec3 tonemapACES(vec3 x) {
    // Subtle gamut inset prevents ACES from shifting pure amethyst violet toward pink
    const mat3 gamutIn = mat3(
        0.96, 0.02, 0.02,
        0.02, 0.97, 0.01,
        0.03, 0.02, 0.95
    );
    const mat3 gamutOut = mat3(
         1.043, -0.021, -0.022,
        -0.021,  1.032, -0.011,
        -0.033, -0.021,  1.054
    );
    vec3 c = max(gamutIn * max(x, vec3(0.0)), vec3(0.0));
    const float a = 2.51;
    const float b = 0.03;
    const float cc = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    c = saturate((c * (a * c + b)) / max(c * (cc * c + d) + e, vec3(1e-5)));
    c = applyCinematicContrastCurve(c);
    return saturate(gamutOut * c);
}

// ------------------------------------------------------------------------------
// 2. High-Contrast Hable / Uncharted 2 Filmic
// ------------------------------------------------------------------------------
vec3 hableCurve(vec3 x) {
    const float A = 0.22;
    const float B = 0.30;
    const float C = 0.10;
    const float D = 0.20;
    const float E = 0.01;
    const float F = 0.30;
    return ((x * (A * x + C * B) + D * E) / max(x * (A * x + B) + D * F, vec3(1e-5))) - E / F;
}

vec3 tonemapHableFilmic(vec3 v) {
    const float W = 11.2;
    vec3 curr = hableCurve(max(v, vec3(0.0)) * 1.45);
    vec3 whiteScale = vec3(1.0) / max(hableCurve(vec3(W)), vec3(1e-5));
    return applyCinematicContrastCurve(saturate(curr * whiteScale));
}

// ------------------------------------------------------------------------------
// 3. Enhanced Khronos PBR Neutral (Faithful True-Color + Mild Contrast Polish)
// ------------------------------------------------------------------------------
vec3 tonemapPBRNeutral(vec3 color) {
    const float startCompression = 0.8 - 0.04;
    const float desaturation = 0.15;

    float x = minOf(color);
    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
    color = max(color - offset, vec3(0.0));

    float peak = maxOf(color);
    if (peak < startCompression) return applyCinematicContrastCurve(saturate(color));

    const float d = 1.0 - startCompression;
    float newPeak = 1.0 - d * d / max(peak + d - startCompression, 1e-5);
    color *= newPeak / max(peak, 1e-5);

    float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0);
    return applyCinematicContrastCurve(saturate(mix(color, vec3(newPeak), g)));
}

// Select active tone mapper on ALREADY-EXPOSED linear HDR input
vec3 applyToneMapExposed(vec3 exposedHDR) {
    vec3 safe = max(exposedHDR, vec3(0.0));
#if TONEMAP_OPERATOR == 0
    return tonemapAgX(safe);
#elif TONEMAP_OPERATOR == 1
    return tonemapACES(safe * 0.86);
#elif TONEMAP_OPERATOR == 2
    return tonemapHableFilmic(safe);
#else
    return tonemapPBRNeutral(safe * 1.04);
#endif
}

// Backward-compatible wrapper multiplying by static EXPOSURE bias
vec3 applyToneMap(vec3 hdrColor) {
    return applyToneMapExposed(max(hdrColor, vec3(0.0)) * float(EXPOSURE));
}

// Natural Vibrance (relative-saturation weighted so dark vivid reds/blues/violets never clip)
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
