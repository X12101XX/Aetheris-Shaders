// ==============================================================================
// Aetheris Shaders — SVGF Edge-Stopping À-Trous Wavelet Filter Helper
// Smooths stochastic 3D voxel ray-traced irradiance while keeping razor-sharp
// block edges, geometric normals, and contact shadow silhouettes!
// ==============================================================================
#ifndef AETHERIS_SVGF_GLSL
#define AETHERIS_SVGF_GLSL

#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

vec4 evaluateSVGFAtrous(
    sampler2D irradVarTex,
    sampler2D depthTex,
    sampler2D normTex,
    vec2 uv,
    vec2 texel,
    float nearPlane,
    float farPlane,
    int stepSize
) {
    float centerDepth = texture(depthTex, uv).r;
    vec4 centerVal = max(texture(irradVarTex, uv), vec4(0.0));
    if (centerDepth >= 0.9999 || isHandDepth(centerDepth)) {
        return centerVal;
    }

    float centerLinZ = linearizeDepth(centerDepth, nearPlane, farPlane);
    vec3 centerN = decodeNormal(texture(normTex, uv).zw);
    float centerLuma = luminance(centerVal.rgb);

    // Precompute adaptive luminance variance bandwidth (wider in noisy pixels, tight on crisp edges)
    float centerVar = max(centerVal.a, 0.0);
    float phiL = max(4.0 * sqrt(centerVar + 1e-4), 0.14);
    float phiZ = max(centerLinZ * 0.045, 0.12) * float(stepSize);

    const float kernel[5] = float[5](1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0);

    vec3  sumRGB = centerVal.rgb * (kernel[2] * kernel[2]);
    float sumVar = centerVar * sq(kernel[2] * kernel[2]);
    float sumW   = kernel[2] * kernel[2];
    float sumW2  = sumW * sumW;

    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            if (dx == 0 && dy == 0) continue;
            vec2 offUV = clamp(uv + vec2(float(dx * stepSize), float(dy * stepSize)) * texel, vec2(0.001), vec2(0.999));
            float sd = texture(depthTex, offUV).r;
            if (sd >= 0.9999 || isHandDepth(sd)) continue;

            float sLinZ = linearizeDepth(sd, nearPlane, farPlane);
            float wZ = exp(-abs(sLinZ - centerLinZ) / phiZ);

            vec3 sN = decodeNormal(texture(normTex, offUV).zw);
            float ndot = max(dot(centerN, sN), 0.0);
            // Compute exact ndot^32 cleanly without pow() NaN risk
            float n2 = ndot * ndot;
            float n4 = n2 * n2;
            float n8 = n4 * n4;
            float n16 = n8 * n8;
            float wN = n16 * n16;

            vec4 sVal = max(texture(irradVarTex, offUV), vec4(0.0));
            float sLuma = luminance(sVal.rgb);
            float wL = exp(-abs(sLuma - centerLuma) / phiL);

            float wk = kernel[dx + 2] * kernel[dy + 2];
            float w  = wk * wZ * wN * wL;
            if (w <= 1e-6) continue;

            sumRGB += sVal.rgb * w;
            sumVar += max(sVal.a, 0.0) * (w * w);
            sumW   += w;
            sumW2  += w * w;
        }
    }

    float invW = 1.0 / max(sumW, 1e-5);
    vec3 outRGB = sumRGB * invW;
    float outVar = sumVar / max(sumW2, 1e-8);
    if (any(isnan(outRGB)) || any(isinf(outRGB))) outRGB = centerVal.rgb;
    if (isnan(outVar) || isinf(outVar)) outVar = 0.0;
    return vec4(max(outRGB, vec3(0.0)), max(outVar, 0.0));
}

#endif
